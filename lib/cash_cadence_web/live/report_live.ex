defmodule CashCadenceWeb.ReportLive do
  use CashCadenceWeb, :live_view

  alias CashCadence.Ledger
  alias CashCadence.Money

  @periods [{"3m", "3 meses", 3}, {"6m", "6 meses", 6}, {"12m", "12 meses", 12}]
  @matrix_limit 12

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Relatórios",
       periods: @periods,
       matrix_limit: @matrix_limit,
       all_categories: false
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    to =
      case parse_month(params["to"]) do
        {:ok, date} ->
          date

        :error ->
          List.first(Ledger.months_with_data()) || Date.beginning_of_month(Date.utc_today())
      end

    period = Enum.find(@periods, hd(@periods), fn {key, _, _} -> key == params["p"] end)
    {key, _label, months} = period
    from = Date.shift(to, month: -(months - 1))

    series = Ledger.monthly_series(from, to)
    matrix = Ledger.category_month_matrix(from, to)

    chart = %{
      type: "bar",
      labels: Enum.map(series, &month_short(&1.competence)),
      datasets: [
        %{
          label: "Receitas",
          color: "--chart-income",
          data: Enum.map(series, &Decimal.to_float(&1.income))
        },
        %{
          label: "Despesas",
          color: "--chart-expense",
          data: Enum.map(series, &Decimal.to_float(&1.expense))
        }
      ]
    }

    socket =
      socket
      |> assign(
        from: from,
        to: to,
        period: key,
        series: series,
        totals: totals(series),
        matrix: matrix,
        steps: heat_steps(matrix),
        incomes: Ledger.income_by_category(from, to),
        chart: chart
      )
      |> assign_table()
      |> push_event("chart:report-chart", chart)

    {:noreply, socket}
  end

  @impl true
  def handle_event("toggle_categories", _params, socket) do
    {:noreply, socket |> update(:all_categories, &(!&1)) |> assign_table()}
  end

  defp assign_table(%{assigns: %{matrix: matrix, all_categories: all?}} = socket) do
    assign(socket, table: if(all?, do: matrix, else: Ledger.fold_matrix(matrix, @matrix_limit)))
  end

  defp foldable?(%{rows: rows}), do: length(rows) > @matrix_limit + 1

  defp cell_path(:rest, _month), do: nil
  defp cell_path(:total, month), do: lancamentos_path(month, nil)
  defp cell_path(nil, month), do: lancamentos_path(month, "none")
  defp cell_path(category_id, month), do: lancamentos_path(month, category_id)

  defp lancamentos_path(month, category) do
    params =
      %{"m" => month_param(month), "kind" => "expense", "category" => category}
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
      |> Map.new()

    ~p"/lancamentos?#{params}"
  end

  defp row_id(%{category_id: nil}), do: "matrix-none"
  defp row_id(%{category_id: id}), do: "matrix-#{id}"

  attr :value, :any, required: true
  attr :path, :string, default: nil

  defp matrix_cell(%{value: nil} = assigns) do
    ~H"""
    <span class="block px-3 py-2 text-base-content/40">—</span>
    """
  end

  defp matrix_cell(%{path: nil} = assigns) do
    ~H"""
    <span class="block px-3 py-2">{amount(@value)}</span>
    """
  end

  defp matrix_cell(assigns) do
    ~H"""
    <.link
      navigate={@path}
      class="block px-3 py-2 transition-colors hover:bg-base-content/10 hover:underline focus-visible:bg-base-content/10 focus-visible:outline-none"
    >
      {amount(@value)}
    </.link>
    """
  end

  defp totals(series) do
    income = series |> Enum.map(& &1.income) |> Money.sum()
    expense = series |> Enum.map(& &1.expense) |> Money.sum()
    %{income: income, expense: expense, net: Decimal.sub(income, expense)}
  end

  defp heat_steps(%{rows: rows}) do
    values =
      rows
      |> Enum.flat_map(fn row -> Map.values(row.totals) end)
      |> Enum.map(&Decimal.to_float/1)
      |> Enum.sort()

    case values do
      [] ->
        []

      values ->
        Enum.map([0.25, 0.5, 0.75], fn q ->
          Enum.at(values, min(round(q * length(values)), length(values) - 1))
        end)
    end
  end

  defp heat_style(nil, _steps), do: nil

  defp heat_style(%Decimal{} = value, steps) do
    float = Decimal.to_float(value)
    step = 1 + Enum.count(steps, &(float > &1))
    "background: var(--seq-#{step})"
  end

  defp saved_share(%{income: income, net: net}) do
    case Money.ratio(net, income) do
      nil -> "—"
      ratio -> ratio |> Decimal.mult(100) |> percent()
    end
  end

  defp period_path(to, key), do: ~p"/relatorios?#{%{"p" => key, "to" => month_param(to)}}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      nav={:reports}
      inbox_count={@inbox_count}
      duplicate_count={@duplicate_count}
    >
      <div class="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 class="text-3xl font-bold tracking-tight">Relatórios</h1>
          <p class="text-sm text-base-content/60">
            {month_range_label(@from, @to)} · {length(@series)} meses de competência
          </p>
        </div>
        <div class="flex flex-wrap items-center gap-2">
          <div class="join">
            <.link
              :for={{key, label, _} <- @periods}
              patch={period_path(@to, key)}
              class={["btn btn-sm join-item", @period == key && "btn-active"]}
            >{label}</.link>
          </div>
          <.month_nav month={@to} base={~p"/relatorios"} params={%{"p" => @period}} />
          <a
            href={
              ~p"/relatorios/export.csv?#{%{"from" => month_param(@from), "to" => month_param(@to)}}"
            }
            class="btn btn-sm"
            download
          >
            <.icon name="hero-arrow-down-tray-micro" class="size-4" /> Exportar CSV
          </a>
        </div>
      </div>

      <.card
        title="Evolução mensal"
        subtitle="Receitas, despesas e quanto sobrou em cada mês de competência"
      >
        <:actions>
          <span class="flex items-center gap-1 text-xs text-base-content/70"><span class="size-2 rounded-full bg-chart-income"></span>
          Receitas</span>
          <span class="flex items-center gap-1 text-xs text-base-content/70"><span class="size-2 rounded-full bg-chart-expense"></span>
          Despesas</span>
        </:actions>
        <div class="grid gap-6 xl:grid-cols-5">
          <div
            id="report-chart"
            phx-hook="Chart"
            phx-update="ignore"
            data-chart={Jason.encode!(@chart)}
            class="h-64 xl:col-span-3"
          >
            <canvas></canvas>
          </div>
          <div class="overflow-x-auto xl:col-span-2">
            <table class="table table-sm">
              <thead>
                <tr>
                  <th>Mês</th><th class="text-right">Receitas</th><th class="text-right">Despesas</th><th class="text-right">
                    Saldo
                  </th><th class="text-right">Guardado</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={month <- @series}>
                  <td>
                    <.link navigate={~p"/?#{%{"m" => month_param(month.competence)}}"}>{month_short(
                      month.competence
                    )}</.link>
                  </td>
                  <td class="tabular text-right text-income">{amount(month.income)}</td>
                  <td class="tabular text-right">{amount(month.expense)}</td>
                  <td class="tabular text-right">{amount(month.net)}</td>
                  <td class="tabular text-right text-base-content/60">{saved_share(month)}</td>
                </tr>
                <tr class="font-semibold">
                  <td>Total</td>
                  <td class="tabular text-right text-income">{amount(@totals.income)}</td>
                  <td class="tabular text-right">{amount(@totals.expense)}</td>
                  <td class="tabular text-right">{amount(@totals.net)}</td>
                  <td class="tabular text-right text-base-content/60">{saved_share(@totals)}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </.card>

      <div class="grid gap-4 xl:grid-cols-3">
        <.card
          title="Categorias × mês (despesas)"
          subtitle={"#{length(@matrix.rows)} categorias · quanto mais escura a célula, maior o gasto · clique num valor para ver os lançamentos"}
          class="xl:col-span-2"
        >
          <:actions :if={foldable?(@matrix)}>
            <button
              type="button"
              id="toggle-categories"
              phx-click="toggle_categories"
              class="btn btn-ghost btn-xs"
            >
              {if @all_categories,
                do: "Só as #{@matrix_limit} maiores",
                else: "Ver as #{length(@matrix.rows)}"}
            </button>
          </:actions>
          <.empty_state :if={@matrix.rows == []} icon="hero-table-cells">
            Nenhuma despesa no período.
          </.empty_state>
          <div :if={@matrix.rows != []} class="overflow-x-auto">
            <table id="category-matrix" class="table table-sm">
              <thead>
                <tr>
                  <th>Categoria</th>
                  <th :for={month <- @matrix.months} class="text-right">{month_short(month)}</th>
                  <th class="text-right">Total</th>
                  <th class="text-right">Média</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={row <- @table.rows} id={row_id(row)}>
                  <td :if={row.category_id == :rest} class="font-medium">
                    <button
                      type="button"
                      phx-click="toggle_categories"
                      class="inline-flex cursor-pointer items-center gap-1 text-base-content/70 transition-colors hover:text-base-content"
                    >
                      Outras {row.count} categorias
                      <.icon name="hero-chevron-down-micro" class="size-4" />
                    </button>
                  </td>
                  <td :if={row.category_id != :rest} class="font-medium">{row.name}</td>
                  <td
                    :for={month <- @matrix.months}
                    class={[
                      "tabular p-0 text-right",
                      row.category_id == :rest && "text-base-content/70"
                    ]}
                    style={row.category_id != :rest && heat_style(row.totals[month], @steps)}
                  >
                    <.matrix_cell value={row.totals[month]} path={cell_path(row.category_id, month)} />
                  </td>
                  <td class="tabular text-right font-semibold">{amount(row.total)}</td>
                  <td class="tabular text-right text-base-content/60">{amount(row.average)}</td>
                </tr>
              </tbody>
              <tfoot>
                <tr id="matrix-total" class="border-t border-base-300 text-base-content">
                  <th>Total</th>
                  <td :for={month <- @matrix.months} class="tabular p-0 text-right font-semibold">
                    <.matrix_cell
                      value={@matrix.totals.totals[month]}
                      path={cell_path(:total, month)}
                    />
                  </td>
                  <td class="tabular text-right font-bold">{amount(@matrix.totals.total)}</td>
                  <td class="tabular text-right text-base-content/60">
                    {amount(@matrix.totals.average)}
                  </td>
                </tr>
              </tfoot>
            </table>
          </div>
        </.card>

        <.card title="Receitas por origem" subtitle={month_range_label(@from, @to)}>
          <.empty_state :if={@incomes == []} icon="hero-banknotes">
            Nenhuma receita no período.
          </.empty_state>
          <div :if={@incomes != []} class="overflow-x-auto">
            <table class="table table-sm">
              <tbody>
                <tr :for={income <- @incomes}>
                  <td>
                    <span :if={income.name}>{income.name}</span>
                    <span
                      :if={income.kind == :person}
                      class="text-[10px] uppercase text-base-content/50"
                    > pessoa</span>
                    <.badge :if={!income.name} kind={:warn}>Sem categoria</.badge>
                  </td>
                  <td class="tabular text-right">{amount(income.total)}</td>
                  <td class="tabular w-16 text-right text-base-content/60">
                    {if income.share, do: income.share |> Decimal.mult(100) |> percent(), else: "—"}
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </.card>
      </div>
    </Layouts.app>
    """
  end
end
