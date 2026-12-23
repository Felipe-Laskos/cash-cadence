defmodule CashCadence.Imports.InboxFilter do
  @moduledoc false

  alias CashCadence.Imports.InvoicePayment

  @groups ~w(high medium none transfer)
  @alerts ~w(with without)
  @kinds ~w(expense income)
  @quiet_flags ~w(uncategorized transfer)

  defstruct group: nil,
            alert: nil,
            kind: nil,
            category: nil,
            account: nil,
            month: nil,
            search: ""

  def parse(params) when is_map(params) do
    %__MODULE__{
      group: one_of(params["confidence"], @groups),
      alert: one_of(params["alert"], @alerts),
      kind: one_of(params["kind"], @kinds),
      category: present(params["category"]),
      account: present(params["account"]),
      month: present(params["month"]),
      search: params["q"] |> present() |> to_string() |> String.trim()
    }
  end

  def to_params(%__MODULE__{} = filter) do
    %{
      "confidence" => filter.group,
      "alert" => filter.alert,
      "kind" => filter.kind,
      "category" => filter.category,
      "account" => filter.account,
      "month" => filter.month,
      "q" => filter.search
    }
  end

  def active?(%__MODULE__{} = filter), do: filter != %__MODULE__{}

  def filter(items, %__MODULE__{} = filter), do: Enum.filter(items, &matches?(&1, filter))

  def group_counts(items, %__MODULE__{} = filter) do
    counts = items |> filter(%{filter | group: nil}) |> Enum.frequencies_by(&group/1)
    Map.new(@groups, &{&1, Map.get(counts, &1, 0)})
  end

  def group(%{kind: :transfer}), do: "transfer"
  def group(%{confidence: :high}), do: "high"
  def group(%{confidence: :medium}), do: "medium"
  def group(_item), do: "none"

  def attention?(item) do
    item.flags -- @quiet_flags != [] or not is_nil(item.match_transaction_id) or
      item.payload["ocr"] == true or InvoicePayment.mirror?(item)
  end

  def month(%{competence: %Date{} = date}), do: Calendar.strftime(date, "%Y-%m")

  defp matches?(item, filter) do
    filter.group in [nil, group(item)] and
      alert_matches?(filter.alert, item) and
      filter.kind in [nil, Atom.to_string(item.kind)] and
      filter.category in [nil, reference(item.suggested_category_id)] and
      filter.account in [nil, reference(item.bank_account_id)] and
      filter.month in [nil, month(item)] and
      search_matches?(filter.search, item)
  end

  defp alert_matches?(nil, _item), do: true
  defp alert_matches?("with", item), do: attention?(item)
  defp alert_matches?("without", item), do: not attention?(item)

  defp reference(nil), do: "none"
  defp reference(id), do: Integer.to_string(id)

  defp search_matches?("", _item), do: true

  defp search_matches?(search, item) do
    amount = item.amount |> Decimal.round(2) |> Decimal.to_string(:normal)

    [
      item.raw_description,
      item.description,
      item.suggested_category && item.suggested_category.name,
      String.replace(amount, ".", ",")
    ]
    |> Enum.any?(&(&1 && String.contains?(fold(&1), fold(search))))
  end

  defp fold(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.downcase()
  end

  defp one_of(value, allowed), do: if(value in allowed, do: value)

  defp present(value) when is_binary(value) and value != "", do: value
  defp present(_value), do: nil
end
