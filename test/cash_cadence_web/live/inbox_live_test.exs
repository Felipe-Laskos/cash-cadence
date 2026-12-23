defmodule CashCadenceWeb.InboxLiveTest do
  use CashCadenceWeb.ConnCase, async: false

  import CashCadence.LedgerFixtures
  import Phoenix.LiveViewTest

  alias CashCadence.{Imports, Ledger}

  @fixtures Path.expand("../../support/fixtures/imports", __DIR__)

  setup :register_and_log_in_user

  test "shows the empty state and the sidebar badge", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/entrada")
    assert html =~ "Nada pendente"
    refute has_element?(view, "aside .badge-primary")
  end

  describe "with pending items" do
    setup do
      food = category_fixture(%{name: "Comida"})

      manual =
        transaction_fixture(%{
          date: ~D[2026-05-22],
          amount: "48.82",
          category_id: food.id,
          description: "Padaria"
        })

      {:ok, batch} = Imports.ingest_file(Path.join(@fixtures, "nubank_conta.ofx"))
      %{batch: batch, manual: manual, items: Imports.list_inbox()}
    end

    test "lists items with their proposals and the pending badge", %{
      conn: conn,
      items: [bakery, tax, income]
    } do
      {:ok, view, html} = live(conn, ~p"/entrada")

      assert html =~ "3 itens aguardam sua revisão"
      assert has_element?(view, "aside .badge-primary", "3")
      assert has_element?(view, "#item-#{bakery.id}", "Compra no débito - PADARIA EXEMPLO")
      assert has_element?(view, "#item-#{bakery.id} button", "Conciliar")
      assert has_element?(view, "#item-#{tax.id} button", "Aprovar")
      assert has_element?(view, "#item-#{income.id}", "R$ 1.000,00")
    end

    test "approves an item with a category typed in the form", %{
      conn: conn,
      items: [_bakery, tax, _income]
    } do
      {:ok, view, _html} = live(conn, ~p"/entrada")

      view
      |> form("#item-#{tax.id}-form",
        item: %{kind: "expense", category_name: "DAS", description: "Simples Nacional"}
      )
      |> render_submit()

      refute has_element?(view, "#item-#{tax.id}")
      assert render(view) =~ "aprovado"
      [transaction] = Ledger.list_transactions(%{competence: ~D[2026-05-01], search: "Simples"})
      assert transaction.category.name == "DAS"
      assert transaction.external_id == tax.external_id
      assert has_element?(view, "aside .badge-primary", "2")
    end

    test "reconciles with the manual transaction and ignores another item", %{
      conn: conn,
      items: [bakery, _tax, income],
      manual: manual
    } do
      {:ok, view, _html} = live(conn, ~p"/entrada")

      view |> element("#item-#{bakery.id} button", "Conciliar") |> render_click()
      refute has_element?(view, "#item-#{bakery.id}")
      assert Ledger.get_transaction!(manual.id).external_id == bakery.external_id

      view |> element("#item-#{income.id} button", "Ignorar") |> render_click()
      refute has_element?(view, "#item-#{income.id}")
      assert Imports.count_pending() == 1
    end

    test "approves every item in view with the values typed in each card", %{
      conn: conn,
      items: [bakery, tax, income]
    } do
      {:ok, view, _html} = live(conn, ~p"/entrada")

      assert has_element?(view, "#inbox-bulk-approve", "Aprovar todos")
      assert has_element?(view, "#inbox-bulk-ignore", "Ignorar todos")

      html =
        render_hook(view, "bulk_approve", %{
          "items" => %{
            to_string(tax.id) => %{"kind" => "expense", "category_name" => "DAS"},
            to_string(income.id) => %{"kind" => "income"}
          }
        })

      assert html =~ "2 itens aprovados."
      assert html =~ "1 item ficou para você decidir"
      assert has_element?(view, "#flash-warning")
      refute has_element?(view, "#item-#{tax.id}")
      refute has_element?(view, "#item-#{income.id}")
      assert has_element?(view, "#item-#{bakery.id} button", "Conciliar")
      assert has_element?(view, "aside .badge-primary", "1")
      assert has_element?(view, "#inbox-bulk-approve[disabled]")

      approved = Enum.find(Ledger.list_transactions(), &(&1.external_id == tax.external_id))
      assert approved.category.name == "DAS"
    end

    test "selects items and acts only on the selection", %{
      conn: conn,
      items: [bakery, tax, income]
    } do
      {:ok, view, _html} = live(conn, ~p"/entrada")

      view |> element("#item-#{income.id}-select") |> render_click()
      assert has_element?(view, "#inbox-selected-count", "1 de 3 selecionado")
      assert has_element?(view, "#inbox-bulk-ignore", "Ignorar 1")

      view |> element("#inbox-bulk-ignore") |> render_click()
      refute has_element?(view, "#item-#{income.id}")
      assert Imports.get_item!(income.id).status == :ignored
      refute has_element?(view, "#inbox-selected-count")

      view |> element("#inbox-select-all") |> render_click()
      assert has_element?(view, "#inbox-selected-count", "2 de 2 selecionados")
      assert has_element?(view, "#inbox-bulk-approve", "Aprovar 1")

      view |> element("#item-#{bakery.id}-select") |> render_click()
      assert has_element?(view, "#inbox-selected-count", "1 de 2 selecionado")

      render_hook(view, "bulk_approve", %{"items" => %{}})
      refute has_element?(view, "#item-#{tax.id}")
      assert has_element?(view, "#item-#{bakery.id}")
      assert Imports.get_item!(bakery.id).status == :pending

      view |> element("#inbox-select-all") |> render_click()
      view |> element("#inbox-clear-selection") |> render_click()
      assert has_element?(view, "#inbox-bulk", "Selecionar todos")
    end

    test "filters by batch and bulk-approves confident items", %{conn: conn, batch: batch} do
      {:ok, view, html} = live(conn, ~p"/entrada?batch=#{batch.id}")
      assert html =~ batch.file_name
      refute has_element?(view, "button", "com alta confiança")
    end
  end

  describe "filters" do
    setup do
      food = category_fixture(%{name: "Comida"})
      bank_account_fixture(%{name: "Nubank", bank: :nubank, kind: :checking})
      {:ok, batch} = Imports.ingest_file(Path.join(@fixtures, "nubank_conta.ofx"))
      [bakery, tax, income] = Imports.list_inbox()

      confident =
        tax
        |> Ecto.Changeset.change(
          confidence: :high,
          suggested_category_id: food.id,
          flags: []
        )
        |> CashCadence.Repo.update!()

      %{batch: batch, bakery: bakery, confident: confident, income: income}
    end

    test "narrows the list by confidence and approves only what is on screen", %{
      conn: conn,
      bakery: bakery,
      confident: confident,
      income: income
    } do
      {:ok, view, _html} = live(conn, ~p"/entrada")
      assert has_element?(view, "button", "Aprovar 1 com alta confiança")
      assert has_element?(view, "#inbox-group-all", "3")
      assert has_element?(view, "#inbox-group-high", "1")

      view |> element("#inbox-group-high") |> render_click()
      assert_patch(view, ~p"/entrada?confidence=high")
      assert has_element?(view, "#item-#{confident.id}")
      refute has_element?(view, "#item-#{bakery.id}")
      assert has_element?(view, "#inbox-filter-summary", "Mostrando 1 de 3")
      assert has_element?(view, "#inbox-bulk-approve", "Aprovar 1")

      render_hook(view, "bulk_approve", %{"items" => %{}})
      assert Imports.get_item!(confident.id).status == :approved
      assert Imports.get_item!(bakery.id).status == :pending
      assert Imports.get_item!(income.id).status == :pending
      assert has_element?(view, "#inbox-empty", "Nenhum item com esses filtros")
    end

    test "combines the selects with the chosen confidence and clears everything", %{
      conn: conn,
      confident: confident,
      income: income
    } do
      {:ok, view, _html} = live(conn, ~p"/entrada?confidence=high")

      view |> form("#inbox-filter-form", %{kind: "income"}) |> render_change()
      assert_patch(view, ~p"/entrada?confidence=high&kind=income")
      refute has_element?(view, "#item-#{confident.id}")

      view |> element("#inbox-group-all") |> render_click()
      assert has_element?(view, "#item-#{income.id}")
      refute has_element?(view, "#item-#{confident.id}")

      view |> element("#inbox-clear-filters") |> render_click()
      assert_patch(view, ~p"/entrada")
      assert has_element?(view, "#item-#{confident.id}")
      refute has_element?(view, "#inbox-filter-summary")
    end

    test "changing the filter drops the selection", %{conn: conn, income: income} do
      {:ok, view, _html} = live(conn, ~p"/entrada")
      view |> element("#item-#{income.id}-select") |> render_click()
      assert has_element?(view, "#inbox-selected-count")

      view |> element("#inbox-group-high") |> render_click()
      refute has_element?(view, "#inbox-selected-count")
    end

    test "keeps the file filter along with the others", %{conn: conn, batch: batch} do
      {:ok, view, _html} = live(conn, ~p"/entrada?batch=#{batch.id}")
      view |> element("#inbox-group-high") |> render_click()
      assert_patch(view, ~p"/entrada?batch=#{batch.id}&confidence=high")
      refute has_element?(view, "#inbox-orphans")
    end
  end

  describe "invoice payments" do
    @describetag :pdftotext

    setup do
      bank_account_fixture(%{name: "Itaú conta", bank: :itau, kind: :checking})
      bank_account_fixture(%{name: "Itaú cartão", bank: :itau, kind: :credit_card})
      {:ok, card} = Imports.ingest_file(Path.join(@fixtures, "itau_fatura.pdf"))
      %{mirror: find_transfer(card)}
    end

    defp find_transfer(batch) do
      Enum.find(Imports.list_inbox(%{batch_id: batch.id}), &(&1.kind == :transfer))
    end

    defp import_outflow(date) do
      {:ok, statement} = Imports.ingest_file(Path.join(@fixtures, "itau_extrato_colunas.pdf"))

      statement
      |> find_transfer()
      |> Ecto.Changeset.change(date: date)
      |> CashCadence.Repo.update!()
    end

    test "asks to wait while the account side is unknown", %{conn: conn, mirror: mirror} do
      import_outflow(~D[2026-05-20])
      {:ok, view, _html} = live(conn, ~p"/entrada")

      assert has_element?(view, "#item-#{mirror.id}-invoice[data-hint='missing']")
    end

    test "says which side to approve and which one to ignore", %{conn: conn, mirror: mirror} do
      outflow = import_outflow(~D[2026-05-06])
      {:ok, view, _html} = live(conn, ~p"/entrada")

      assert has_element?(
               view,
               "#item-#{outflow.id}-invoice[data-hint='outflow']",
               "Provavelmente é para aprovar"
             )

      assert has_element?(
               view,
               "#item-#{mirror.id}-invoice[data-hint='waiting']",
               "Provavelmente é para ignorar"
             )

      assert has_element?(view, "#item-#{mirror.id}-invoice b", "em 06/05 pela Itaú conta")

      view |> form("#item-#{outflow.id}-form") |> render_submit()

      assert has_element?(
               view,
               "#item-#{mirror.id}-invoice[data-hint='booked']",
               "já está no livro"
             )
    end

    test "approving in bulk leaves the card side behind", %{conn: conn, mirror: mirror} do
      outflow = import_outflow(~D[2026-05-06])
      {:ok, view, _html} = live(conn, ~p"/entrada?confidence=transfer")
      assert has_element?(view, "#inbox-bulk-approve", "Aprovar 1")

      render_hook(view, "bulk_approve", %{"items" => %{}})
      assert Imports.get_item!(outflow.id).status == :approved
      assert Imports.get_item!(mirror.id).status == :pending
      assert has_element?(view, "#flash-warning", "pagamento de fatura repetido")
    end

    test "the warning filter isolates the card side", %{conn: conn, mirror: mirror} do
      outflow = import_outflow(~D[2026-05-06])
      {:ok, view, _html} = live(conn, ~p"/entrada?confidence=transfer&alert=with")

      assert has_element?(view, "#item-#{mirror.id}")
      refute has_element?(view, "#item-#{outflow.id}")
      assert has_element?(view, "#inbox-bulk-ignore", "Ignorar 1")
    end
  end

  test "warns about items whose account was not recognized", %{conn: conn} do
    {:ok, _batch} = Imports.ingest_file(Path.join(@fixtures, "nubank_conta.ofx"))
    {:ok, view, _html} = live(conn, ~p"/entrada")

    assert has_element?(view, "#inbox-orphans", "3 itens entraram sem conta reconhecida")

    [item | _] = Imports.list_inbox()
    item |> Ecto.Changeset.change(confidence: :high, flags: []) |> CashCadence.Repo.update!()
    {:ok, view, _html} = live(conn, ~p"/entrada")
    refute has_element?(view, "button", "com alta confiança")
  end

  test "shows the batch warnings and the extracted text when filtering by batch", %{conn: conn} do
    {:ok, batch} = Imports.ingest_file(Path.join(@fixtures, "nubank_conta.ofx"))

    batch =
      batch
      |> Ecto.Changeset.change(
        warnings: ["Saldo de 20/05/2026 não bate: o extrato mostra R$ 1,00."],
        raw_text: "TEXTO BRUTO DO EXTRATO"
      )
      |> CashCadence.Repo.update!()

    {:ok, view, html} = live(conn, ~p"/entrada?batch=#{batch.id}")
    assert html =~ "O arquivo não fechou por completo"
    assert html =~ "Saldo de 20/05/2026 não bate"
    assert has_element?(view, "details summary", "Texto extraído do arquivo")
    assert has_element?(view, "details pre", "TEXTO BRUTO DO EXTRATO")

    {:ok, _view, html} = live(conn, ~p"/entrada")
    refute html =~ "O arquivo não fechou por completo"
  end

  test "approves with a corrected date and amount", %{conn: conn} do
    {:ok, _batch} = Imports.ingest_file(Path.join(@fixtures, "nubank_conta.ofx"))

    bakery =
      Enum.find(Imports.list_inbox(), &(&1.description == "Compra no débito: PADARIA EXEMPLO"))

    {:ok, view, _html} = live(conn, ~p"/entrada")

    view
    |> form("#item-#{bakery.id}-form",
      item: %{
        kind: "expense",
        category_name: "Comida",
        description: "Padaria",
        date: "2026-04-28",
        amount: "49,90"
      }
    )
    |> render_submit()

    assert render(view) =~ "49,90 aprovado."
    [transaction] = Ledger.list_transactions()
    assert transaction.date == ~D[2026-04-28]
    assert transaction.competence == ~D[2026-04-01]
    assert Decimal.equal?(transaction.amount, Decimal.new("49.90"))
  end

  test "keeps the item when the corrected amount is invalid", %{conn: conn} do
    {:ok, _batch} = Imports.ingest_file(Path.join(@fixtures, "nubank_conta.ofx"))

    bakery =
      Enum.find(Imports.list_inbox(), &(&1.description == "Compra no débito: PADARIA EXEMPLO"))

    {:ok, view, _html} = live(conn, ~p"/entrada")

    html =
      view
      |> form("#item-#{bakery.id}-form",
        item: %{kind: "expense", category_name: "Comida", amount: "abc"}
      )
      |> render_submit()

    assert html =~ "Não foi possível aprovar"
    assert Imports.count_pending() == 3
  end

  test "wires the item category field to the suggestion combobox", %{conn: conn} do
    category_fixture(%{name: "Comida"})
    {:ok, _batch} = Imports.ingest_file(Path.join(@fixtures, "nubank_conta.ofx"))

    bakery =
      Enum.find(Imports.list_inbox(), &(&1.description == "Compra no débito: PADARIA EXEMPLO"))

    {:ok, view, _html} = live(conn, ~p"/entrada")

    field = "#item-#{bakery.id}-category[phx-hook='Combobox'][role='combobox']"

    assert has_element?(view, field)
    assert has_element?(view, "#item-#{bakery.id}-category-listbox[role='listbox']")
    assert render(element(view, field)) =~ "Comida"
  end
end
