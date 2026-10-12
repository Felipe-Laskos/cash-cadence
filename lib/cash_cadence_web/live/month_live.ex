defmodule CashCadenceWeb.MonthLive do
  use CashCadenceWeb, :live_view

  alias CashCadence.{Budgets, Ledger, Money}

  @category_colors ~w(--chart-cat-1 --chart-cat-2 --chart-cat-3 --chart-cat-4 --chart-cat-5 --chart-cat-6)

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def handle_params(params, _uri, socket) do
    month =
      case parse_month(params["m"]) do
        {:ok, date} -> date
        :error -> Date.beginning_of_month(Date.utc_today())
      end

    {:noreply, socket |> assign(month: month, page_title: month_title(month)) |> load()}
  end

  defp load(%{assigns: %{month: month}} = socket) do
    totals = Ledger.month_totals(month)
    previous = Ledger.month_totals(Date.shift(month, month: -1))
    coverage = Budgets.coverage(month, totals.income)
    series = Ledger.monthly_series(Date.shift(month, month: -5), month)
    categories = Ledger.expenses_by_category(month)
    slices = category_slices(categories, month)
    monthly_chart = monthly_chart(series)
    category_chart = category_chart(slices)

    socket
    |> assign(
      totals: totals,
      previous: previous,
      coverage: coverage,
      panel: coverage.panel,
      slices: slices,
      category_count: length(categories),
      slice_total: totals.expense,
      recent: %{competence: month} |> Ledger.list_transactions() |> Enum.take(5),
      upcoming: upcoming(month),
      all_time: Ledger.all_time_totals(),
      savings_rate: Money.ratio(totals.net, totals.income),
      monthly_chart: monthly_chart,
      category_chart: category_chart
    )
    |> push_event("chart:monthly-chart", monthly_chart)
    |> push_event("chart:category-chart", category_chart)
  end

  defp category_slices(categories, month) do
    {top, rest} = Enum.split(categories, length(@category_colors))

    slices =
      top
      |> Enum.zip(@category_colors)
      |> Enum.map(fn {row, color} -> category_slice(row, color, month) end)

    case rest do
      [] ->
        slices

      [row] ->
        slices ++ [category_slice(row, "--chart-cat-other", month)]

      rest ->
        slices ++
          [
            %{
              id: "category-other",
              name: "Outros",
              total: rest |> Enum.map(& &1.total) |> Money.sum(),
              color: "--chart-cat-other",
              path: nil,
              children: Enum.map(rest, &category_slice(&1, nil, month))
            }
          ]
    end
  end

  defp category_slice(row, color, month) do
    category = row.category_id || "none"

    %{
      id: "category-#{category}",
      name: row.name || "Sem categoria",
      total: row.total,
      color: color,
      path:
        ~p"/lancamentos?#{%{"m" => month_param(month), "kind" => "expense", "category" => category}}",
      children: []
    }
  end

  defp slice_class,
    do:
      "-mx-2 flex cursor-pointer items-center gap-2 rounded-field px-2 py-1 transition-colors hover:bg-base-300 focus-visible:bg-base-300 focus-visible:outline-none"

  attr :slice, :map, required: true
  attr :total, :any, required: true
  attr :expandable, :boolean, default: false

  defp slice_row(assigns) do
    ~H"""
    <span
      :if={@slice.color}
      class="size-2 shrink-0 rounded-full"
      style={"background: var(#{@slice.color})"}
    ></span>
    <span class="truncate">{@slice.name}</span>
    <span :if={@expandable} class="badge badge-ghost badge-xs shrink-0">
      {length(@slice.children)}
    </span>
    <.icon
      :if={@expandable}
      name="hero-chevron-down-micro"
      class="size-4 shrink-0 text-base-content/50 transition-transform group-open:rotate-180"
    />
    <span class="tabular ml-auto shrink-0 font-medium">{brl(@slice.total)}</span>
    <span class="tabular w-10 shrink-0 text-right text-base-content/50">
      {share(@slice.total, @total)}%
    </span>
    """
  end

  defp monthly_chart(series) do
    %{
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
  end

  defp category_chart(slices) do
    %{
      type: "doughnut",
      labels: Enum.map(slices, & &1.name),
      datasets: [
        %{
          data: Enum.map(slices, &Decimal.to_float(&1.total)),
          colors: Enum.map(slices, & &1.color)
        }
      ]
    }
  end

  defp upcoming(month) do
    if month == Date.beginning_of_month(Date.utc_today()),
      do: Budgets.upcoming(7),
      else: %{soon: [], overdue: []}
  end

  defp due_text(%{bill: bill, due_on: due_on, remaining: remaining}),
    do: "#{bill.name} (dia #{due_on.day} · #{brl(remaining)})"

  defp share(%Decimal{} = part, total) do
    case Money.ratio(part, total) do
      nil -> 0
      ratio -> ratio |> Decimal.mult(100) |> Decimal.round(0) |> Decimal.to_integer()
    end
  end

  defp status_text(%{status: :paid, over: over}) do
    if Money.positive?(over), do: "Pago · #{amount(over)} acima", else: "Pago"
  end

  defp status_text(%{status: :partial, remaining: remaining}),
    do: "Parcial · faltam #{amount(remaining)}"

  defp status_text(%{status: :unpaid}), do: "Em aberto"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      nav={:month}
      inbox_count={@inbox_count}
      duplicate_count={@duplicate_count}
    >
      <div class="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 class="text-3xl font-bold tracking-tight">{month_title(@month)}</h1>
          <p class="text-sm text-base-content/60">
            Mês de competência · {@totals.count} {if @totals.count == 1,
              do: "lançamento",
              else: "lançamentos"}
          </p>
        </div>
        <div class="flex flex-wrap items-center gap-2">
          <.month_nav month={@month} base={~p"/"} />
          <.link
            navigate={~p"/lancamentos?#{%{"m" => month_param(@month), "new" => "1"}}"}
            class="btn btn-primary btn-sm"
          >
            <.icon name="hero-plus-micro" class="size-4" /> Adicionar lançamento
          </.link>
        </div>
      </div>

      <div class="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <.kpi label="Receitas do mês">
          <span class="text-base font-medium text-base-content/50">R$</span> {amount(@totals.income)}
          <:footer>
            <.delta current={@totals.income} previous={@previous.income} label="vs mês anterior" />
          </:footer>
        </.kpi>
        <.kpi label="Despesas do mês">
          <span class="text-base font-medium text-base-content/50">R$</span> {amount(@totals.expense)}
          <:footer>
            <div class="space-y-1">
              <.delta
                current={@totals.expense}
                previous={@previous.expense}
                label="vs mês anterior"
                good_when={:down}
              />
              <span :if={Money.positive?(@totals.reimbursed)}>
                líquidas de {brl(@totals.reimbursed)} em reembolsos
              </span>
            </div>
          </:footer>
        </.kpi>
        <.kpi label="Saldo do mês">
          <span class={[@totals.net |> Money.positive?() && "text-income"]}>
            <span class="text-base font-medium text-base-content/50">R$</span> {amount(@totals.net)}
          </span>
          <:footer>
            <span :if={@savings_rate}><b>{@savings_rate |> Decimal.mult(100) |> percent()}</b>
            da receita ficou guardada</span>
            <span :if={!@savings_rate}>sem receita no mês</span>
          </:footer>
        </.kpi>
        <.kpi label="Cobertura das fixas">
          <div class="flex items-center gap-3 text-sm">
            <.badge :if={@panel.count > 0} kind={if(@coverage.covered?, do: :paid, else: :unpaid)}>
              <.icon
                name={
                  if(@coverage.covered?,
                    do: "hero-check-micro",
                    else: "hero-exclamation-triangle-micro"
                  )
                }
                class="size-3"
              />
              {if @coverage.covered?, do: "Coberto", else: "Déficit"}
            </.badge>
            <span class="font-medium text-base-content/70">{@panel.paid_count} de {@panel.count} pagas</span>
          </div>
          <:footer>
            <div class="space-y-2">
              <.progress value={share(@panel.expected_total, @totals.income)} kind={:paid} />
              <span>{brl(@panel.expected_total)} esperado ·
              <b>{share(@panel.expected_total, @totals.income)}%</b>
              da receita</span>
            </div>
          </:footer>
        </.kpi>
      </div>

      <div
        :if={@upcoming.soon != [] or @upcoming.overdue != []}
        id="upcoming-bills"
        class="alert alert-warning alert-soft items-start text-sm"
      >
        <.icon name="hero-bell-alert-micro" class="mt-0.5 size-4" />
        <div class="space-y-1">
          <p :if={@upcoming.overdue != []}>
            <b>Atrasadas:</b> {Enum.map_join(@upcoming.overdue, " · ", &due_text/1)}
          </p>
          <p :if={@upcoming.soon != []}>
            <b>Vencem nos próximos 7 dias:</b> {Enum.map_join(@upcoming.soon, " · ", &due_text/1)}
          </p>
        </div>
        <.link navigate={~p"/fixas"} class="btn btn-sm">Ver fixas</.link>
      </div>

      <div class="grid gap-4 xl:grid-cols-3">
        <.card
          title="Receitas × despesas por mês"
          subtitle="Últimos 6 meses de competência"
          class="xl:col-span-2"
        >
          <:actions>
            <span class="flex items-center gap-1 text-xs text-base-content/70"><span class="size-2 rounded-full bg-chart-income"></span>
            Receitas</span>
            <span class="flex items-center gap-1 text-xs text-base-content/70"><span class="size-2 rounded-full bg-chart-expense"></span>
            Despesas</span>
          </:actions>
          <div
            id="monthly-chart"
            phx-hook="Chart"
            phx-update="ignore"
            data-chart={Jason.encode!(@monthly_chart)}
            class="relative h-64 xl:h-auto xl:min-h-64 xl:flex-1"
          >
            <canvas class="absolute inset-0"></canvas>
          </div>
        </.card>

        <.card
          title="Despesas por categoria"
          subtitle={"#{month_label(@month)} · #{@category_count} #{if @category_count == 1, do: "categoria", else: "categorias"} · clique para ver os lançamentos"}
        >
          <.empty_state :if={@slices == []} icon="hero-chart-pie">
            Nenhuma despesa neste mês.
          </.empty_state>
          <div
            :if={@slices != []}
            class="flex flex-col gap-5 sm:flex-row sm:items-center xl:flex-col xl:items-stretch"
          >
            <div
              id="category-chart"
              phx-hook="Chart"
              phx-update="ignore"
              data-chart={Jason.encode!(@category_chart)}
              class="relative size-36 shrink-0 self-center"
            >
              <canvas></canvas>
            </div>
            <ul id="category-breakdown" class="min-w-0 flex-1 space-y-0.5 text-sm">
              <li :for={slice <- @slices} id={slice.id}>
                <.link :if={slice.children == []} navigate={slice.path} class={slice_class()}>
                  <.slice_row slice={slice} total={@slice_total} />
                </.link>
                <details
                  :if={slice.children != []}
                  id="category-other-details"
                  phx-mounted={JS.ignore_attributes(["open"])}
                  class="group"
                >
                  <summary class={[slice_class(), "list-none [&::-webkit-details-marker]:hidden"]}>
                    <.slice_row slice={slice} total={@slice_total} expandable />
                  </summary>
                  <ul class="mt-0.5 mb-1 ml-3 space-y-0.5 border-l border-base-300 pl-2">
                    <li :for={child <- slice.children} id={child.id}>
                      <.link navigate={child.path} class={slice_class()}>
                        <.slice_row slice={child} total={@slice_total} />
                      </.link>
                    </li>
                  </ul>
                </details>
              </li>
            </ul>
          </div>
        </.card>
      </div>

      <div class="grid gap-4 xl:grid-cols-3">
        <.card
          title={"Despesas fixas · #{month_name(@month)}"}
          subtitle="Esperado × pago no mês, por categoria"
          class="xl:col-span-2"
        >
          <.empty_state :if={@panel.items == []} icon="hero-arrow-path">
            Nenhuma despesa fixa cadastrada.
          </.empty_state>
          <div :if={@panel.items != []} class="overflow-x-auto">
            <table class="table table-sm">
              <thead>
                <tr>
                  <th>Despesa fixa</th>
                  <th class="text-right">Esperado</th>
                  <th class="text-right">Pago</th>
                  <th class="w-44">Progresso</th>
                  <th>Status</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={item <- @panel.items}>
                  <td class="font-medium">
                    {item.bill.name}
                    <span :if={item.installment} class="text-base-content/60">
                      ({item.installment.number}/{item.installment.of})
                    </span>
                  </td>
                  <td class="tabular text-right">{amount(item.expected)}</td>
                  <td class="tabular text-right">{amount(item.paid)}</td>
                  <td><.progress value={item.progress} kind={item.status} /></td>
                  <td>
                    <.badge kind={item.status}>{status_text(item)}</.badge>
                    <.badge :if={item.overdue?} kind={:unpaid}>venceu dia {item.due_on.day}</.badge>
                  </td>
                </tr>
              </tbody>
            </table>
            <div class="flex flex-wrap justify-between gap-4 pt-3 text-sm text-base-content/70">
              <span>Esperado <b class="tabular text-base-content">{brl(@panel.expected_total)}</b></span>
              <span>Pago <b class="tabular text-base-content">{brl(@panel.paid_total)}</b></span>
              <span>Em aberto <b class="tabular text-warning">{brl(@panel.open_total)}</b></span>
            </div>
          </div>
        </.card>

        <div class="space-y-4">
          <.card title="Últimos lançamentos">
            <:actions>
              <.link navigate={~p"/lancamentos?#{%{"m" => month_param(@month)}}"}>Ver todos</.link>
            </:actions>
            <.empty_state :if={@recent == []} icon="hero-list-bullet">
              Nenhum lançamento em {month_label(@month)}.
            </.empty_state>
            <ul :if={@recent != []} class="divide-y divide-base-300 text-sm">
              <li :for={transaction <- @recent} class="flex items-center gap-3 py-2">
                <span class="font-mono text-xs text-base-content/50">{short_date(transaction.date)}</span>
                <span class="truncate">{(transaction.category && transaction.category.name) ||
                  transaction.description || "Sem categoria"}</span>
                <.money value={transaction.amount} kind={transaction.kind} class="ml-auto" />
              </li>
            </ul>
          </.card>

          <.card title="Acumulado" subtitle="Todos os meses registrados">
            <dl class="space-y-2 text-sm">
              <div class="flex justify-between">
                <dt class="text-base-content/70">Receitas</dt><dd class="tabular font-semibold text-income">
                  {brl(@all_time.income)}
                </dd>
              </div>
              <div class="flex justify-between">
                <dt class="text-base-content/70">Despesas</dt><dd class="tabular font-semibold">
                  {brl(@all_time.expense)}
                </dd>
              </div>
              <div class="flex justify-between border-t border-base-300 pt-2">
                <dt class="text-base-content/70">Saldo</dt><dd class="tabular text-base font-bold">
                  {brl(@all_time.net)}
                </dd>
              </div>
            </dl>
          </.card>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
