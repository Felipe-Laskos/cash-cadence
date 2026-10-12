defmodule CashCadence.LedgerMatrixTest do
  use CashCadence.DataCase, async: true

  import CashCadence.LedgerFixtures

  alias CashCadence.Ledger

  defp assert_money(actual, expected),
    do:
      assert(
        Decimal.equal?(actual, Decimal.new(expected)),
        "expected #{expected}, got #{inspect(actual)}"
      )

  test "keeps every category and a total that matches the monthly series" do
    food = category_fixture()
    fuel = category_fixture()
    friend = category_fixture(%{kind: :person})
    dinner = transaction_fixture(%{date: ~D[2026-04-10], amount: "100.00", category_id: food.id})
    transaction_fixture(%{date: ~D[2026-05-11], amount: "200.00", category_id: fuel.id})
    transaction_fixture(%{date: ~D[2026-05-12], amount: "15.00"})

    refund =
      transaction_fixture(%{
        date: ~D[2026-05-03],
        kind: :income,
        amount: "40.00",
        category_id: friend.id
      })

    {:ok, _} = Ledger.link_reimbursement(refund, dinner)

    matrix = Ledger.category_month_matrix(~D[2026-04-01], ~D[2026-05-01])

    for %{competence: month, expense: expense} <-
          Ledger.monthly_series(~D[2026-04-01], ~D[2026-05-01]) do
      assert_money(matrix.totals.totals[month], Decimal.to_string(expense))
    end

    assert_money(matrix.totals.total, "275.00")
    assert length(matrix.rows) == 3

    food_row = Enum.find(matrix.rows, &(&1.category_id == food.id))
    assert_money(food_row.totals[~D[2026-05-01]], "-40.00")
    assert_money(food_row.total, "60.00")
    assert Enum.find(matrix.rows, &is_nil(&1.category_id)).name == "Sem categoria"
  end

  test "filtered_totals matches every matrix cell, counting a refund in the month it arrives" do
    food = category_fixture()
    friend = category_fixture(%{kind: :person})
    dinner = transaction_fixture(%{date: ~D[2026-04-10], amount: "100.00", category_id: food.id})
    transaction_fixture(%{date: ~D[2026-05-11], amount: "30.00", category_id: food.id})
    transaction_fixture(%{date: ~D[2026-05-12], amount: "15.00"})

    refund =
      transaction_fixture(%{
        date: ~D[2026-05-03],
        kind: :income,
        amount: "40.00",
        category_id: friend.id
      })

    {:ok, _} = Ledger.link_reimbursement(refund, dinner)

    matrix = Ledger.category_month_matrix(~D[2026-04-01], ~D[2026-05-01])

    for row <- matrix.rows, {month, cell} <- row.totals do
      filters = %{competence: month, kind: :expense, category_id: row.category_id || :none}
      assert_money(Ledger.filtered_totals(filters).expense, Decimal.to_string(cell))
    end

    april = Ledger.filtered_totals(%{competence: ~D[2026-04-01], category_id: food.id})
    may = Ledger.filtered_totals(%{competence: ~D[2026-05-01], category_id: food.id})

    assert_money(april.expense, "100.00")
    assert_money(may.expense, "-10.00")
    assert_money(may.income, "0")
  end

  test "fold_matrix keeps the largest rows and sums the rest into one" do
    for tens <- 1..5 do
      transaction_fixture(%{amount: "#{tens}0.00", category_id: category_fixture().id})
    end

    matrix = Ledger.category_month_matrix(~D[2026-05-01], ~D[2026-05-01])
    assert Ledger.fold_matrix(matrix, 4) == matrix

    assert %{rows: [first, second, %{category_id: :rest, count: 3} = rest]} =
             Ledger.fold_matrix(matrix, 2)

    assert_money(first.total, "50.00")
    assert_money(second.total, "40.00")
    assert_money(rest.totals[~D[2026-05-01]], "60.00")
    assert_money(rest.total, "60.00")
  end
end
