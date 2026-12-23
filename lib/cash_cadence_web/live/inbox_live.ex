defmodule CashCadenceWeb.InboxLive do
  use CashCadenceWeb, :live_view

  alias CashCadence.{Imports, Ledger}
  alias CashCadence.Imports.{InboxFilter, InvoicePayment}

  @kinds [{"Despesa", "expense"}, {"Receita", "income"}, {"Transferência", "transfer"}]
  @groups [
    {"Todos", nil},
    {"Confiança alta", "high"},
    {"Confiança média", "medium"},
    {"Sem categoria", "none"},
    {"Transferências", "transfer"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Caixa de entrada", kinds: @kinds, groups: @groups)
     |> stream_configure(:items, dom_id: &"item-#{&1.id}")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    batch = params["batch"] && Imports.get_batch!(params["batch"])
    {:noreply, socket |> assign(batch: batch, filter: InboxFilter.parse(params)) |> reload()}
  end

  defp reload(socket) do
    items = list_items(socket)

    socket
    |> assign(
      category_options: category_options(Ledger.category_suggestions()),
      selected: MapSet.new()
    )
    |> track(items)
    |> stream(:items, InboxFilter.filter(items, socket.assigns.filter), reset: true)
  end

  defp list_items(%{assigns: %{batch: batch}}),
    do: Imports.list_inbox(%{batch_id: batch && batch.id})

  defp track(%{assigns: %{filter: filter}} = socket, all_items) do
    items = InboxFilter.filter(all_items, filter)

    socket
    |> assign(
      count: length(items),
      total: length(all_items),
      filtered?: InboxFilter.active?(filter),
      group_counts: InboxFilter.group_counts(all_items, filter),
      facets: facets(all_items),
      orphans: Enum.count(all_items, &is_nil(&1.bank_account_id)),
      confident: Enum.count(items, &(&1.confidence == :high and &1.flags == [])),
      view_ids: Enum.map(items, & &1.id),
      held_ids: items |> Enum.filter(&Imports.needs_decision?/1) |> MapSet.new(& &1.id),
      invoice_hints: InvoicePayment.hints(all_items),
      inbox_count: Imports.count_pending(),
      batches: Imports.pending_batches()
    )
    |> put_bulk()
  end

  defp facets(items) do
    %{
      categories: facet(items, & &1.suggested_category, "Sem sugestão"),
      accounts: facet(items, & &1.bank_account, "Conta não reconhecida"),
      months:
        items
        |> Enum.group_by(&InboxFilter.month/1)
        |> Enum.sort_by(&elem(&1, 0), :desc)
        |> Enum.map(fn {value, [item | _] = group} ->
          {"#{month_label(item.competence)} (#{length(group)})", value}
        end)
    }
  end

  defp facet(items, reference, missing) do
    {known, unknown} = items |> Enum.group_by(reference) |> Map.pop(nil, []) |> swap()

    options =
      known
      |> Enum.sort_by(fn {entry, _items} -> String.downcase(entry.name) end)
      |> Enum.map(fn {entry, group} -> {"#{entry.name} (#{length(group)})", "#{entry.id}"} end)

    if unknown == [], do: options, else: options ++ [{"#{missing} (#{length(unknown)})", "none"}]
  end

  defp swap({left, right}), do: {right, left}

  defp inbox_path(%{filter: filter, batch: batch}, overrides) do
    params =
      filter
      |> InboxFilter.to_params()
      |> Map.put("batch", batch && batch.id)
      |> Map.merge(overrides)
      |> Map.reject(fn {_key, value} -> value in [nil, ""] end)

    ~p"/entrada?#{params}"
  end

  defp group_hint("high"),
    do:
      "Regra sua ou lugar que você já categorizou mais de uma vez. Leia por cima e aprove juntos."

  defp group_hint("medium"),
    do: "O app viu esse nome uma vez só, ou achou pelo valor de uma fixa. Leia um a um."

  defp group_hint("none"),
    do: "Lugares novos. Preencha a categoria no cartão; da próxima vez ela já vem sugerida."

  defp group_hint("transfer"),
    do: "Dinheiro entre as suas contas e pagamento de fatura: não conta como gasto nem receita."

  defp group_hint(_group), do: nil

  defp put_bulk(%{assigns: assigns} = socket) do
    scope = scope_ids(assigns)
    held = Enum.count(scope, &MapSet.member?(assigns.held_ids, &1))
    selected = MapSet.size(assigns.selected)

    assign(socket,
      bulk: %{
        selected: selected,
        size: length(scope),
        held: held,
        approvable: length(scope) - held,
        all: selected > 0 and selected == length(assigns.view_ids)
      }
    )
  end

  defp scope_ids(%{selected: selected, view_ids: view_ids}) do
    if MapSet.size(selected) == 0,
      do: view_ids,
      else: Enum.filter(view_ids, &MapSet.member?(selected, &1))
  end

  defp drop_items(socket, ids) do
    items = list_items(socket)

    ids
    |> Enum.reduce(socket, &stream_delete_by_dom_id(&2, :items, "item-#{&1}"))
    |> assign(selected: MapSet.difference(socket.assigns.selected, MapSet.new(ids)))
    |> track(items)
    |> refresh_invoice_hints(items, socket.assigns.invoice_hints)
  end

  defp refresh_invoice_hints(%{assigns: assigns} = socket, items, previous) do
    items
    |> Enum.filter(
      &(&1.id in assigns.view_ids and
          hint_state(assigns.invoice_hints, &1) != hint_state(previous, &1))
    )
    |> Enum.reduce(socket, &stream_insert(&2, :items, &1))
  end

  defp hint_state(hints, item) do
    case hints[item.id] do
      {state, _other_side} -> state
      nil -> nil
    end
  end

  defp repeated_invoice?(hints, item), do: hint_state(hints, item) in [:booked, :waiting]

  defp other_competence?(%{competence: %Date{} = competence, date: %Date{} = date}),
    do: competence.year != date.year or competence.month != date.month

  defp other_competence?(_item), do: false

  defp counterpart_noun(:income), do: "receita"
  defp counterpart_noun(_kind), do: "despesa"

  defp after_action(socket, item, message) do
    socket
    |> drop_items([item.id])
    |> put_flash(:info, message)
  end

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {id, ""} -> id
      _other -> nil
    end
  end

  defp parse_id(_id), do: nil

  defp attrs_by_id(items) when is_map(items) do
    for {key, %{} = attrs} <- items,
        id when is_integer(id) <- [parse_id(key)],
        into: %{},
        do: {id, attrs}
  end

  defp attrs_by_id(_items), do: %{}

  defp count_of(1, singular, _plural), do: "1 #{singular}"
  defp count_of(count, _singular, plural), do: "#{count} #{plural}"

  defp approved_kind(%{failed: [_ | _]}), do: :error
  defp approved_kind(%{held: [_ | _]}), do: :warning
  defp approved_kind(_outcome), do: :info

  defp approved_message(%{approved: approved, held: held, failed: failed}) do
    [
      "#{count_of(length(approved), "item aprovado", "itens aprovados")}.",
      held != [] &&
        "#{count_of(length(held), "item ficou", "itens ficaram")} para você decidir: conciliação, possível duplicata ou pagamento de fatura repetido.",
      failed != [] &&
        "#{count_of(length(failed), "item não passou", "itens não passaram")}: confira tipo, categoria, data e valor."
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" ")
  end

  defp approve_confirm(%{approvable: approvable, held: held}) do
    question =
      "Aprovar #{count_of(approvable, "item", "itens")} com o que está preenchido em cada cartão?"

    if held > 0,
      do:
        question <>
          " #{count_of(held, "item fica", "itens ficam")} na caixa para você decidir: conciliação, possível duplicata ou pagamento de fatura repetido.",
      else: question
  end

  defp ignore_confirm(%{size: size}),
    do: "Ignorar #{count_of(size, "item", "itens")}? Saem da caixa sem virar lançamento."

  @impl true
  def handle_event("filter", params, socket) do
    overrides = Map.take(params, ~w(alert kind category account month batch q))
    {:noreply, push_patch(socket, to: inbox_path(socket.assigns, overrides))}
  end

  def handle_event("approve", %{"item_id" => id, "item" => attrs}, socket) do
    item = Imports.get_item!(id)

    case Imports.approve(item, attrs) do
      {:ok, transaction} ->
        {:noreply,
         after_action(
           socket,
           item,
           "Lançamento de #{brl(transaction.amount)} aprovado." <>
             forecast_note(item, transaction)
         )}

      {:error, _changeset} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Não foi possível aprovar: confira tipo, categoria, data e valor."
         )}
    end
  end

  def handle_event("merge", %{"id" => id}, socket) do
    item = Imports.get_item!(id)

    case Imports.merge(item, item.match_transaction) do
      {:ok, _transaction} ->
        {:noreply, after_action(socket, item, "Conciliado com o lançamento já existente.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Não foi possível conciliar.")}
    end
  end

  def handle_event("ignore", %{"id" => id}, socket) do
    item = Imports.get_item!(id)
    {:ok, _} = Imports.ignore(item)
    {:noreply, after_action(socket, item, "Item ignorado.")}
  end

  def handle_event("toggle_select", %{"id" => id}, socket) do
    id = parse_id(id)

    selected =
      cond do
        id not in socket.assigns.view_ids -> socket.assigns.selected
        MapSet.member?(socket.assigns.selected, id) -> MapSet.delete(socket.assigns.selected, id)
        true -> MapSet.put(socket.assigns.selected, id)
      end

    {:noreply, socket |> assign(selected: selected) |> put_bulk()}
  end

  def handle_event("toggle_all", _params, socket) do
    selected =
      if socket.assigns.bulk.all,
        do: MapSet.new(),
        else: MapSet.new(socket.assigns.view_ids)

    {:noreply, socket |> assign(selected: selected) |> put_bulk()}
  end

  def handle_event("clear_selection", _params, socket) do
    {:noreply, socket |> assign(selected: MapSet.new()) |> put_bulk()}
  end

  def handle_event("bulk_approve", params, socket) do
    outcome =
      socket.assigns
      |> scope_ids()
      |> Imports.approve_items(attrs_by_id(params["items"]))

    {:noreply,
     socket
     |> drop_items(outcome.approved)
     |> put_flash(approved_kind(outcome), approved_message(outcome))}
  end

  def handle_event("bulk_ignore", _params, socket) do
    ignored = socket.assigns |> scope_ids() |> Imports.ignore_items()

    {:noreply,
     socket
     |> drop_items(ignored)
     |> put_flash(:info, "#{count_of(length(ignored), "item ignorado", "itens ignorados")}.")}
  end

  def handle_event("approve_all", _params, socket) do
    approved =
      Imports.approve_high_confidence(%{
        batch_id: socket.assigns.batch && socket.assigns.batch.id
      })

    {:noreply,
     socket
     |> put_flash(
       :info,
       "#{approved} #{if approved == 1, do: "item aprovado", else: "itens aprovados"} automaticamente."
     )
     |> reload()}
  end

  defp forecast_note(item, transaction) do
    case Imports.installment_forecast(item, transaction) do
      nil ->
        ""

      %{remaining: remaining, ends_on: ends_on} ->
        " #{remaining} #{if remaining == 1, do: "parcela prevista", else: "parcelas previstas"} em Despesas fixas até #{month_short(ends_on)}."
    end
  end

  defp source_label(item) do
    bank =
      case item.batch.bank do
        :nubank -> "Nubank"
        :itau -> "Itaú"
        _ -> "Extrato"
      end

    account = item.bank_account && item.bank_account.name
    Enum.join(Enum.reject([bank, account, format_label(item.batch.format)], &is_nil/1), " · ")
  end

  defp format_label(:ofx), do: "OFX"
  defp format_label(:csv), do: "CSV"
  defp format_label(:pdf), do: "PDF"
  defp format_label(:image), do: "Foto"

  defp hint_label(%{"bank_category" => category} = payload) do
    Enum.join(Enum.reject([category, payload["city"]], &is_nil/1), " · ")
  end

  defp hint_label(_payload), do: nil

  defp confidence_badge(%{confidence: :high} = item),
    do: {:paid, "confiança alta" <> source(item)}

  defp confidence_badge(%{confidence: :medium} = item),
    do: {:warn, "confiança média" <> source(item)}

  defp confidence_badge(_item), do: nil

  defp source(%{payload: %{"suggestion_source" => "rule"}}), do: " · regra"
  defp source(%{payload: %{"suggestion_source" => "memory"}}), do: " · memória"
  defp source(%{payload: %{"suggestion_source" => "bill"}}), do: " · fixa"
  defp source(_item), do: ""

  defp category_default(item) do
    (item.suggested_category && item.suggested_category.name) ||
      (item.match_transaction && item.match_transaction.category &&
         item.match_transaction.category.name) || ""
  end

  defp group_count(counts, nil), do: counts |> Map.values() |> Enum.sum()
  defp group_count(counts, group), do: Map.fetch!(counts, group)

  defp other_account(%{bank_account: %{name: name}}), do: " pela #{name}"
  defp other_account(_other), do: ""

  attr :id, :string, required: true
  attr :hint, :any, required: true

  defp invoice_hint(%{hint: nil} = assigns), do: ~H""

  defp invoice_hint(%{hint: {:outflow, _}} = assigns) do
    ~H"""
    <div id={@id} data-hint="outflow" class="alert alert-success alert-soft py-2 text-sm">
      <.icon name="hero-check-circle-micro" class="size-4" />
      <span>
        <b>Provavelmente é para aprovar.</b>
        É o dinheiro saindo da conta para pagar a fatura do cartão. Não conta como gasto, porque as
        compras já entram pela própria fatura.
      </span>
    </div>
    """
  end

  defp invoice_hint(%{hint: {:missing, _}} = assigns) do
    ~H"""
    <div id={@id} data-hint="missing" class="alert alert-warning alert-soft py-2 text-sm">
      <.icon name="hero-exclamation-triangle-micro" class="size-4" />
      <span>
        <b>Espere para decidir.</b>
        É o pagamento da fatura visto pelo cartão, mas a saída da conta ainda não apareceu. Importe
        o extrato da conta desse período: é por lá que o pagamento entra no livro, e aí este aqui
        pode ser ignorado.
      </span>
    </div>
    """
  end

  defp invoice_hint(%{hint: {state, other}} = assigns) do
    assigns = assign(assigns, state: state, other: other)

    ~H"""
    <div id={@id} data-hint={@state} class="alert alert-warning alert-soft py-2 text-sm">
      <.icon name="hero-no-symbol-micro" class="size-4" />
      <span>
        <b>Provavelmente é para ignorar.</b>
        É o mesmo pagamento de fatura visto pelo cartão. A saída de
        <b>{brl(@other.amount)} em {short_date(@other.date)}{other_account(@other)}</b>
        {if @state == :booked,
          do: "já está no livro.",
          else: "também está nesta caixa: aprove aquela e ignore esta."}
      </span>
    </div>
    """
  end

  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, default: nil
  attr :options, :list, required: true

  defp filter_select(assigns) do
    ~H"""
    <select
      :if={@options != [] or @value}
      id={"inbox-filter-#{@name}"}
      name={@name}
      aria-label={@label |> String.split(":") |> hd()}
      class={["select select-sm w-auto max-w-56", @value && "border-primary/60"]}
    >
      <option value="">{@label}</option>
      <option :for={{label, value} <- @options} value={value} selected={value == @value}>
        {label}
      </option>
    </select>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      nav={:inbox}
      inbox_count={@inbox_count}
      duplicate_count={@duplicate_count}
    >
      <div class="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 class="text-3xl font-bold tracking-tight">Caixa de entrada</h1>
          <p class="text-sm text-base-content/60">
            {@total} {if @total == 1, do: "item aguarda", else: "itens aguardam"} sua revisão
            <span :if={@batch}> · lote <span class="font-mono text-xs">{@batch.file_name}</span>
            <.link patch={~p"/entrada"} class="ml-1">ver todos</.link></span>
          </p>
        </div>
        <div class="flex flex-wrap items-center gap-2">
          <.link navigate={~p"/importar"} class="btn btn-sm"><.icon
            name="hero-arrow-up-tray-micro"
            class="size-4"
          /> Importar arquivo</.link>
          <button
            :if={@confident > 0 and @orphans == 0 and not @filtered?}
            type="button"
            phx-click="approve_all"
            class="btn btn-primary btn-sm"
            data-confirm={"Aprovar #{@confident} itens de alta confiança sem revisar um a um?"}
          >
            <.icon name="hero-check-micro" class="size-4" /> Aprovar {@confident} com alta confiança
          </button>
        </div>
      </div>

      <div
        :if={@batch && @batch.warnings != []}
        class="alert alert-warning alert-soft items-start text-sm"
      >
        <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4" />
        <div>
          <p class="font-semibold">O arquivo não fechou por completo. Confira antes de aprovar:</p>
          <ul class="mt-1 list-disc space-y-1 pl-4">
            <li :for={warning <- @batch.warnings}>{warning}</li>
          </ul>
        </div>
      </div>
      <details
        :if={@batch && @batch.raw_text}
        class="collapse collapse-arrow border border-base-300 bg-base-100"
      >
        <summary class="collapse-title text-sm font-semibold">Texto extraído do arquivo</summary>
        <div class="collapse-content">
          <p class="mb-2 text-xs text-base-content/60">
            É o que o leitor de PDF enxergou. Se faltou algo na lista abaixo, lance à mão em <.link
              navigate={~p"/lancamentos"}
              class="underline"
            >Lançamentos</.link>.
          </p>
          <pre class="max-h-96 overflow-auto rounded-box bg-base-200 p-3 font-mono text-xs leading-relaxed">{@batch.raw_text}</pre>
        </div>
      </details>

      <div
        :if={@orphans > 0}
        id="inbox-orphans"
        class="alert alert-warning alert-soft items-start text-sm"
      >
        <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4" />
        <p>
          <b>{count_of(@orphans, "item entrou", "itens entraram")} sem conta reconhecida.</b>
          Assim o app não liga transferências entre as suas contas, e elas contam como gasto e
          receita. Antes de aprovar, envie o mesmo arquivo de novo em <.link
            navigate={~p"/importar"}
            class="underline"
          >Importar</.link>, escolhendo a conta: ele substitui o que está aqui.
        </p>
      </div>

      <section
        :if={@total > 0 or @filtered? or @batch}
        id="inbox-filters"
        class="space-y-3 rounded-box border border-base-300 bg-base-100 p-3"
      >
        <nav class="flex flex-wrap gap-1.5" aria-label="Filtrar por confiança">
          <.link
            :for={{label, value} <- @groups}
            id={"inbox-group-#{value || "all"}"}
            patch={inbox_path(assigns, %{"confidence" => value})}
            aria-current={@filter.group == value && "true"}
            class={[
              "btn btn-sm gap-2 transition-colors",
              @filter.group == value && "btn-primary",
              @filter.group != value && "btn-ghost border-base-300"
            ]}
          >
            {label}
            <span class="tabular text-xs opacity-70">{group_count(@group_counts, value)}</span>
          </.link>
        </nav>
        <form
          id="inbox-filter-form"
          phx-change="filter"
          phx-submit="filter"
          class="flex flex-wrap items-center gap-2"
        >
          <label class="input input-sm w-full sm:w-60">
            <.icon name="hero-magnifying-glass-micro" class="size-4 opacity-60" />
            <input
              type="search"
              name="q"
              value={@filter.search}
              placeholder="Buscar nome ou valor"
              aria-label="Buscar nome ou valor"
              phx-debounce="300"
            />
          </label>
          <.filter_select
            name="category"
            label="Categoria: todas"
            value={@filter.category}
            options={@facets.categories}
          />
          <.filter_select
            name="kind"
            label="Tipo: todos"
            value={@filter.kind}
            options={[{"Despesa", "expense"}, {"Receita", "income"}]}
          />
          <.filter_select
            name="alert"
            label="Avisos: tanto faz"
            value={@filter.alert}
            options={[{"Só sem aviso", "without"}, {"Só com aviso", "with"}]}
          />
          <.filter_select
            name="account"
            label="Conta: todas"
            value={@filter.account}
            options={@facets.accounts}
          />
          <.filter_select
            name="month"
            label="Mês: todos"
            value={@filter.month}
            options={@facets.months}
          />
          <.filter_select
            name="batch"
            label="Arquivo: todos"
            value={@batch && Integer.to_string(@batch.id)}
            options={Enum.map(@batches, &{"#{&1.file_name} (#{&1.count})", "#{&1.id}"})}
          />
          <.link
            :if={@filtered? or @batch}
            id="inbox-clear-filters"
            patch={~p"/entrada"}
            class="btn btn-ghost btn-sm text-base-content/70"
          >
            <.icon name="hero-x-mark-micro" class="size-4" /> Limpar filtros
          </.link>
        </form>
        <p
          :if={@filtered?}
          id="inbox-filter-summary"
          class="text-sm text-base-content/70"
          aria-live="polite"
        >
          <b class="text-base-content">Mostrando {@count} de {@total}.</b> {group_hint(@filter.group)}
        </p>
      </section>

      <div
        :if={@count > 0}
        id="inbox-bulk"
        phx-hook=".InboxBulk"
        data-selected={Enum.join(@selected, ",")}
        data-partial={to_string(@bulk.selected > 0 and not @bulk.all)}
        class={[
          "sticky top-3 z-10 flex flex-wrap items-center gap-x-3 gap-y-2 rounded-box border px-4 py-2.5 shadow-sm backdrop-blur transition-colors duration-200",
          @bulk.selected == 0 && "border-base-300 bg-base-100/85",
          @bulk.selected > 0 && "border-primary/40 bg-base-100/90"
        ]}
      >
        <label class="flex cursor-pointer select-none items-center gap-3 text-sm">
          <input
            id="inbox-select-all"
            type="checkbox"
            data-select-all
            checked={@bulk.all}
            phx-click="toggle_all"
            class="checkbox checkbox-sm checkbox-primary"
            aria-label="Selecionar todos os itens"
          />
          <span :if={@bulk.selected == 0} class="text-base-content/70">
            {if @filtered?, do: "Selecionar #{@count} da lista", else: "Selecionar todos"}
          </span>
          <span :if={@bulk.selected > 0} id="inbox-selected-count" class="font-medium">
            {@bulk.selected} de {@count} {if @bulk.selected == 1,
              do: "selecionado",
              else: "selecionados"}
          </span>
        </label>
        <button
          :if={@bulk.selected > 0}
          id="inbox-clear-selection"
          type="button"
          phx-click="clear_selection"
          class="btn btn-ghost btn-xs text-base-content/60"
        >
          Limpar
        </button>
        <div class="ml-auto flex flex-wrap items-center gap-2">
          <button
            id="inbox-bulk-ignore"
            type="button"
            phx-click="bulk_ignore"
            data-confirm={ignore_confirm(@bulk)}
            class="btn btn-ghost btn-sm"
          >
            <.icon name="hero-x-mark-micro" class="size-4" />
            {if @bulk.selected == 0 and not @filtered?,
              do: "Ignorar todos",
              else: "Ignorar #{@bulk.size}"}
          </button>
          <button
            id="inbox-bulk-approve"
            type="button"
            phx-click={JS.dispatch("inbox:approve", to: "#inbox-bulk")}
            data-confirm={approve_confirm(@bulk)}
            disabled={@bulk.approvable == 0}
            class="btn btn-primary btn-sm"
          >
            <.icon name="hero-check-micro" class="size-4" />
            {if @bulk.selected == 0 and not @filtered?,
              do: "Aprovar todos",
              else: "Aprovar #{@bulk.approvable}"}
          </button>
        </div>
      </div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".InboxBulk">
        export default {
          mounted() {
            this.el.addEventListener("inbox:approve", () => this.approve())
            this.sync()
          },
          updated() { this.sync() },
          sync() {
            const selected = new Set(this.el.dataset.selected.split(",").filter(id => id !== ""))
            document.querySelectorAll("#inbox [data-select]").forEach(box => {
              box.checked = selected.has(box.dataset.select)
            })
            const all = this.el.querySelector("[data-select-all]")
            if (all) all.indeterminate = this.el.dataset.partial === "true"
          },
          approve() {
            const items = {}
            document.querySelectorAll("#inbox form[data-item]").forEach(form => {
              const attrs = {}
              new FormData(form).forEach((value, key) => {
                const field = key.match(/^item\[(.+)\]$/)
                if (field) attrs[field[1]] = value
              })
              items[form.dataset.item] = attrs
            })
            this.pushEvent("bulk_approve", {items})
          }
        }
      </script>

      <div id="inbox" phx-update="stream" class="space-y-3">
        <div id="inbox-empty" class="hidden only:block">
          <.empty_state :if={@total == 0} icon="hero-inbox">
            Nada pendente. Importe um extrato em <.link navigate={~p"/importar"} class="underline">Importar</.link>.
          </.empty_state>
          <.empty_state :if={@total > 0} icon="hero-funnel">
            Nenhum item com esses filtros. <.link patch={~p"/entrada"} class="underline">Ver todos</.link>.
          </.empty_state>
        </div>
        <article
          :for={{dom_id, item} <- @streams.items}
          id={dom_id}
          class={[
            "card border bg-base-100 transition-colors duration-200",
            "has-[[data-select]:checked]:border-primary/70 has-[[data-select]:checked]:bg-primary/5",
            item.flags != [] && "border-warning/50",
            item.flags == [] && "border-base-300"
          ]}
        >
          <form
            id={"#{dom_id}-form"}
            data-item={item.id}
            phx-submit="approve"
            phx-hook=".TransferCategory"
            class="card-body gap-3 p-4 lg:grid lg:grid-cols-[12rem_1fr_9rem_auto] lg:items-center"
          >
            <input type="hidden" name="item_id" value={item.id} />
            <div class="flex min-w-0 items-start gap-3">
              <input
                id={"#{dom_id}-select"}
                type="checkbox"
                data-select={item.id}
                checked={MapSet.member?(@selected, item.id)}
                phx-click="toggle_select"
                phx-value-id={item.id}
                class="checkbox checkbox-sm checkbox-primary mt-0.5"
                aria-label="Selecionar item"
              />
              <div class="min-w-0 space-y-1 text-xs text-base-content/60">
                <.badge kind={:neutral} class="h-auto max-w-full whitespace-normal py-1 text-left">
                  <.icon name="hero-building-library-micro" class="size-3" /> {source_label(item)}
                </.badge>
                <div class="font-mono">{full_date(item.posted_on || item.date)}</div>
                <div :if={other_competence?(item)} class="text-base-content/50">
                  competência {month_label(item.competence)}
                </div>
              </div>
            </div>

            <div class="min-w-0 space-y-2">
              <p class="truncate font-mono text-sm text-base-content/70" title={item.raw_description}>
                {item.raw_description}
              </p>
              <div class="flex flex-wrap items-center gap-2">
                <select name="item[kind]" class="select select-sm w-36">
                  <option
                    :for={{label, value} <- @kinds}
                    value={value}
                    selected={Atom.to_string(item.kind) == value}
                  >
                    {label}
                  </option>
                </select>
                <.combobox
                  name="item[category_name]"
                  value={category_default(item)}
                  id={"#{dom_id}-category"}
                  options={@category_options}
                  placeholder="Categoria"
                  class="input input-sm w-44"
                  wrapper_class={nil}
                />
                <input
                  type="text"
                  name="item[description]"
                  value={item.description}
                  placeholder="Descrição"
                  class="input input-sm w-56"
                />
                <input
                  type="text"
                  name="item[date]"
                  value={full_date(item.date)}
                  inputmode="numeric"
                  maxlength="10"
                  placeholder="dd/mm/aaaa"
                  phx-hook=".BrDate"
                  id={"#{dom_id}-date"}
                  class="input input-sm w-32 font-mono"
                  aria-label="Data"
                />
                <input
                  type="text"
                  name="item[amount]"
                  value={input_amount(item.amount)}
                  inputmode="decimal"
                  class="input input-sm w-28 text-right font-mono"
                  aria-label="Valor"
                />
                <.badge :if={item.payload["ocr"]} kind={:warn}>
                  <.icon name="hero-eye-micro" class="size-3" /> lido por OCR: confira data e valor
                </.badge>
                <.badge
                  :if={confidence_badge(item)}
                  kind={elem(confidence_badge(item), 0)}
                >
                  <.icon name="hero-sparkles-micro" class="size-3" /> {elem(
                    confidence_badge(item),
                    1
                  )}
                </.badge>
                <.badge :if={"uncategorized" in item.flags} kind={:warn}>
                  sem categoria conhecida
                </.badge>
                <.badge :if={item.payload["installment"]} kind={:neutral}>
                  parcela {item.payload["installment"]["number"]}/{item.payload["installment"]["of"]}
                </.badge>
                <.badge :if={hint_label(item.payload)} kind={:neutral}>
                  Itaú: {hint_label(item.payload)}
                </.badge>
                <.badge :if={item.payload["bill_name"]} kind={:accent}>
                  <.icon name="hero-arrow-path-micro" class="size-3" />
                  fixa: {item.payload["bill_name"]}
                </.badge>
              </div>
              <div :if={item.match_transaction} class="alert alert-info alert-soft py-2 text-sm">
                <.icon name="hero-arrows-right-left-micro" class="size-4" />
                <span>
                  Você já lançou à mão <b>{(item.match_transaction.category && item.match_transaction.category.name) || item.match_transaction.description || "sem categoria"} · {brl(item.match_transaction.amount)} em {short_date(item.match_transaction.date)}</b>.
                  Conciliar só anexa os dados do banco a esse lançamento.
                  <b :if={item.match_transaction.competence != item.competence}>
                    Mas aquele lançamento está na competência de {month_label(
                      item.match_transaction.competence
                    )} e este é de {month_label(item.competence)}: se forem meses diferentes de
                    verdade, aprove como novo em vez de conciliar.
                  </b>
                </span>
              </div>
              <.invoice_hint hint={@invoice_hints[item.id]} id={"#{dom_id}-invoice"} />
              <div
                :if={
                  item.counterpart_transaction && "settled" not in item.flags &&
                    is_nil(@invoice_hints[item.id])
                }
                class="alert alert-warning alert-soft py-2 text-sm"
              >
                <.icon name="hero-arrow-path-micro" class="size-4" />
                <span :if={item.counterpart_transaction.kind == :transfer}>
                  Parece transferência: há um lançamento de {brl(item.counterpart_transaction.amount)} em {short_date(
                    item.counterpart_transaction.date
                  )} do outro lado.
                </span>
                <label
                  :if={item.counterpart_transaction.kind != :transfer}
                  class="flex flex-wrap items-center gap-2"
                >
                  <input
                    type="checkbox"
                    name="item[link_counterpart]"
                    value="true"
                    checked
                    class="checkbox checkbox-sm"
                  />
                  <span>
                    Parece transferência: há um lançamento de
                    <b>{brl(item.counterpart_transaction.amount)} em {short_date(
                      item.counterpart_transaction.date
                    )}</b>
                    do outro lado. Marcado, aquele lançamento também vira transferência e para de
                    contar como {counterpart_noun(item.counterpart_transaction.kind)}.
                  </span>
                </label>
              </div>
              <div
                :if={"transfer" in item.flags and is_nil(item.counterpart_transaction)}
                class="alert alert-warning alert-soft py-2 text-sm"
              >
                <.icon name="hero-arrow-path-micro" class="size-4" />
                <span>Parece transferência entre suas contas: o outro lado também está na caixa de entrada.</span>
              </div>
              <div
                :if={item.payload["reimbursement_of_id"]}
                class="alert alert-info alert-soft py-2 text-sm"
              >
                <.icon name="hero-arrow-uturn-left-micro" class="size-4" />
                <label class="flex flex-wrap items-center gap-2">
                  <input
                    type="checkbox"
                    name="item[link_reimbursement]"
                    value="true"
                    checked
                    class="checkbox checkbox-sm"
                  />
                  <span>
                    Parece reembolso da despesa <b>{item.payload["reimbursement_description"]} · {item.payload[
                      "reimbursement_date"
                    ]
                    |> Date.from_iso8601!()
                    |> short_date()}</b>. Marcado, abate da despesa em vez de contar como receita.
                  </span>
                </label>
              </div>
              <div
                :if={"possible_duplicate" in item.flags}
                class="alert alert-warning alert-soft py-2 text-sm"
              >
                <.icon name="hero-exclamation-triangle-micro" class="size-4" />
                <span>Já existe um lançamento com mesma data, valor e descrição.</span>
              </div>
            </div>

            <div class="tabular text-right text-lg font-bold">
              <.money value={item.amount} kind={item.kind} currency />
            </div>

            <div class="flex flex-wrap items-center justify-end gap-1">
              <button
                :if={item.match_transaction}
                type="button"
                phx-click="merge"
                phx-value-id={item.id}
                class="btn btn-primary btn-sm"
              >
                <.icon name="hero-arrows-right-left-micro" class="size-4" /> Conciliar
              </button>
              <button
                type="submit"
                data-confirm={
                  "possible_duplicate" in item.flags &&
                    "Já existe um lançamento com mesma data, valor e descrição. Aprovar mesmo assim?"
                }
                class={[
                  "btn btn-sm",
                  if(item.match_transaction || repeated_invoice?(@invoice_hints, item),
                    do: "btn-ghost",
                    else: "btn-primary"
                  )
                ]}
              >
                <.icon name="hero-check-micro" class="size-4" /> {if item.match_transaction,
                  do: "É outro",
                  else: "Aprovar"}
              </button>
              <button
                type="button"
                phx-click="ignore"
                phx-value-id={item.id}
                class={[
                  "btn btn-sm",
                  if(repeated_invoice?(@invoice_hints, item), do: "btn-primary", else: "btn-ghost")
                ]}
              >Ignorar</button>
            </div>
          </form>
          <script :type={Phoenix.LiveView.ColocatedHook} name=".BrDate">
            export default {
              mounted() { this.el.addEventListener("input", () => this.mask()) },
              mask() {
                const digits = this.el.value.replace(/\D/g, "").slice(0, 8)
                const parts = [digits.slice(0, 2), digits.slice(2, 4), digits.slice(4, 8)]
                this.el.value = parts.filter(part => part !== "").join("/")
              }
            }
          </script>
          <script :type={Phoenix.LiveView.ColocatedHook} name=".TransferCategory">
            export default {
              mounted() { this.sync(); this.el.addEventListener("change", () => this.sync()) },
              updated() { this.sync() },
              sync() {
                const kind = this.el.querySelector("select[name='item[kind]']")
                const category = this.el.querySelector("input[name='item[category_name]']")
                if (!kind || !category) return
                const transfer = kind.value === "transfer"
                category.disabled = transfer
                category.placeholder = transfer ? "transferência não tem categoria" : "Categoria"
                if (transfer) category.value = ""
              }
            }
          </script>
        </article>
      </div>
    </Layouts.app>
    """
  end
end
