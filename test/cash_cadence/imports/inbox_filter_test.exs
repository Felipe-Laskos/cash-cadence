defmodule CashCadence.Imports.InboxFilterTest do
  use ExUnit.Case, async: true

  alias CashCadence.Imports.{InboxFilter, InboxItem}
  alias CashCadence.Ledger.Category

  defp item(id, attrs) do
    struct!(
      %InboxItem{
        id: id,
        kind: :expense,
        confidence: :none,
        amount: Decimal.new("10.00"),
        competence: ~D[2026-05-01],
        raw_description: "PIX ENVIADO LOJA EXEMPLO",
        flags: [],
        suggested_category: nil
      },
      attrs
    )
  end

  defp items do
    bakery = %Category{id: 7, name: "Pães"}

    [
      item(1,
        confidence: :high,
        suggested_category_id: 7,
        suggested_category: bakery,
        bank_account_id: 1,
        raw_description: "PIX QRS PADARIA SÃO JOÃO",
        amount: Decimal.new("1234.5")
      ),
      item(2, confidence: :high, kind: :income, flags: ["reimbursement"], bank_account_id: 2),
      item(3, confidence: :medium, competence: ~D[2026-06-01], bank_account_id: 1),
      item(4, flags: ["uncategorized"]),
      item(5, kind: :transfer, flags: ["transfer"], bank_account_id: 1),
      item(6, confidence: :high, flags: ["possible_duplicate"], bank_account_id: 1)
    ]
  end

  defp ids(params),
    do: items() |> InboxFilter.filter(InboxFilter.parse(params)) |> Enum.map(& &1.id)

  test "shows everything without filters and ignores unknown values" do
    assert ids(%{}) == [1, 2, 3, 4, 5, 6]

    assert ids(%{"confidence" => "nada", "kind" => "x", "alert" => "", "q" => " "}) ==
             Enum.to_list(1..6)

    refute InboxFilter.active?(InboxFilter.parse(%{"confidence" => "nada"}))
    assert InboxFilter.active?(InboxFilter.parse(%{"confidence" => "high"}))
  end

  test "splits the items by confidence, keeping transfers apart" do
    assert ids(%{"confidence" => "high"}) == [1, 2, 6]
    assert ids(%{"confidence" => "medium"}) == [3]
    assert ids(%{"confidence" => "none"}) == [4]
    assert ids(%{"confidence" => "transfer"}) == [5]
  end

  test "separates what carries a warning, where missing category and transfer are not one" do
    assert ids(%{"alert" => "with"}) == [2, 6]
    assert ids(%{"alert" => "without"}) == [1, 3, 4, 5]
  end

  test "filters by kind, category, account and month" do
    assert ids(%{"kind" => "income"}) == [2]
    assert ids(%{"category" => "7"}) == [1]
    assert ids(%{"category" => "none"}) == [2, 3, 4, 5, 6]
    assert ids(%{"account" => "1"}) == [1, 3, 5, 6]
    assert ids(%{"account" => "none"}) == [4]
    assert ids(%{"month" => "2026-06"}) == [3]
  end

  test "searches name, category and amount without caring about accents" do
    assert ids(%{"q" => "sao joao"}) == [1]
    assert ids(%{"q" => "paes"}) == [1]
    assert ids(%{"q" => "1234,50"}) == [1]
    assert ids(%{"q" => "loja"}) == [2, 3, 4, 5, 6]
  end

  test "combines filters and counts each group under the other ones" do
    assert ids(%{"confidence" => "high", "alert" => "without"}) == [1]

    counts =
      InboxFilter.group_counts(
        items(),
        InboxFilter.parse(%{"confidence" => "high", "account" => "1"})
      )

    assert counts == %{"high" => 2, "medium" => 1, "none" => 0, "transfer" => 1}
  end

  test "survives the round trip through the address bar" do
    params = %{"confidence" => "high", "category" => "none", "month" => "2026-05", "q" => "pix"}
    filter = InboxFilter.parse(params)

    assert filter |> InboxFilter.to_params() |> InboxFilter.parse() == filter
  end
end
