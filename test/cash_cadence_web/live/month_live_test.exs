defmodule CashCadenceWeb.MonthLiveTest do
  use CashCadenceWeb.ConnCase, async: true

  import CashCadence.BudgetsFixtures
  import CashCadence.LedgerFixtures
  import CashCadenceWeb.Format, only: [month_title: 1]
  import Phoenix.LiveViewTest

  test "redirects anonymous users to the login page", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, ~p"/")
  end

  describe "when logged in" do
    setup :register_and_log_in_user

    setup do
      food = category_fixture(%{name: "Comida"})
      transaction_fixture(%{date: ~D[2026-05-07], kind: :income, amount: "6500.00"})

      transaction_fixture(%{
        date: ~D[2026-05-22],
        kind: :expense,
        amount: "48.82",
        category_id: food.id
      })

      bill = recurring_bill_fixture(%{name: "Academia", expected_amount: "120.00"})

      transaction_fixture(%{
        date: ~D[2026-05-10],
        kind: :expense,
        amount: "60.00",
        category_id: bill.category_id
      })

      :ok
    end

    test "renders totals, charts and the fixed-expense panel", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/?m=2026-05")

      assert html =~ "Maio 2026"
      assert html =~ "6.500,00"
      assert html =~ "108,82"
      assert has_element?(view, "#monthly-chart canvas")
      assert has_element?(view, "#category-chart canvas")
      assert has_element?(view, "table td", "Academia")
      assert html =~ "Parcial · faltam 60,00"
      assert html =~ "Coberto"
    end

    test "navigates to the previous month", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/?m=2026-05")

      html = view |> element("a[aria-label='Mês anterior']") |> render_click()
      assert_patch(view, ~p"/?m=2026-04")
      assert html =~ "Abril 2026"
      assert html =~ "Nenhum lançamento em abril 2026"
    end

    test "falls back to the current month for invalid params", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/?m=nope")
      assert html =~ month_title(Date.utc_today())
    end
  end

  describe "category breakdown" do
    setup :register_and_log_in_user

    defp spend_in_categories(count) do
      for index <- 1..count do
        category = category_fixture()

        transaction_fixture(%{
          date: ~D[2026-05-10],
          amount: "#{100 - index}.00",
          category_id: category.id
        })

        category
      end
    end

    defp category_path(category_id),
      do: ~p"/lancamentos?#{%{"m" => "2026-05", "kind" => "expense", "category" => category_id}}"

    test "links each category to its transactions and opens up the smaller ones", %{conn: conn} do
      {top, rest} = 8 |> spend_in_categories() |> Enum.split(6)
      transaction_fixture(%{date: ~D[2026-05-11], amount: "1.00"})

      {:ok, view, html} = live(conn, ~p"/?m=2026-05")

      assert html =~ "9 categorias"

      for category <- top do
        assert has_element?(
                 view,
                 "#category-breakdown > li > a[href='#{category_path(category.id)}']"
               )
      end

      assert has_element?(view, "#category-other-details summary", "Outros")

      for category <- rest do
        assert has_element?(
                 view,
                 "#category-other-details a[href='#{category_path(category.id)}']",
                 category.name
               )
      end

      assert has_element?(
               view,
               "#category-other-details a[href='#{category_path("none")}']",
               "Sem categoria"
             )
    end

    test "shows a lone seventh category on its own line", %{conn: conn} do
      last = 7 |> spend_in_categories() |> List.last()

      {:ok, view, _html} = live(conn, ~p"/?m=2026-05")

      refute has_element?(view, "#category-other-details")
      assert has_element?(view, "#category-breakdown > li > a[href='#{category_path(last.id)}']")
    end
  end

  describe "upcoming bills" do
    setup :register_and_log_in_user

    test "warns about bills due soon and overdue in the current month", %{conn: conn} do
      today = Date.utc_today()
      soon_day = if today.day <= 25, do: today.day + 3, else: today.day
      recurring_bill_fixture(%{name: "Internet", expected_amount: "99.90", due_day: soon_day})

      if today.day > 1 do
        recurring_bill_fixture(%{name: "Aluguel", expected_amount: "1000.00", due_day: 1})
      end

      {:ok, view, html} = live(conn, ~p"/")
      assert has_element?(view, "#upcoming-bills", "Internet")
      assert html =~ "dia #{soon_day}"
      if today.day > 1, do: assert(has_element?(view, "#upcoming-bills", "Atrasadas"))

      {:ok, view, _html} = live(conn, ~p"/?m=2026-01")
      refute has_element?(view, "#upcoming-bills")
    end
  end
end
