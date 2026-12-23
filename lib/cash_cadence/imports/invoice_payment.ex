defmodule CashCadence.Imports.InvoicePayment do
  @moduledoc false

  import Ecto.Query, warn: false

  alias CashCadence.Imports.InboxItem
  alias CashCadence.Ledger.Transaction
  alias CashCadence.Repo

  @window_days 2
  @outflow_labels ["FATURA PAGA", "PAGAMENTO DE FATURA"]

  def mirror?(%{kind: :transfer, payload: %{"section" => "payments"}}), do: true
  def mirror?(_item), do: false

  def outflow?(%{kind: :transfer, normalized_description: text} = item) when is_binary(text),
    do: not mirror?(item) and String.contains?(text, @outflow_labels)

  def outflow?(_item), do: false

  def hints(items) do
    outflows = for item <- items, outflow?(item), into: %{}, do: {item.id, {:outflow, nil}}
    items |> Enum.filter(&mirror?/1) |> mirror_hints() |> Map.merge(outflows)
  end

  defp mirror_hints([]), do: %{}

  defp mirror_hints(mirrors) do
    amounts = Enum.map(mirrors, & &1.amount)
    booked = booked(amounts)
    waiting = amounts |> waiting() |> Enum.filter(&outflow?/1)

    Map.new(mirrors, fn mirror ->
      {mirror.id,
       find(:booked, booked, mirror) || find(:waiting, waiting, mirror) || {:missing, nil}}
    end)
  end

  defp booked(amounts) do
    Repo.all(
      from t in Transaction,
        where: t.kind == :transfer and is_nil(t.deleted_at) and t.amount in ^amounts,
        preload: :bank_account
    )
  end

  defp waiting(amounts) do
    Repo.all(
      from i in InboxItem,
        where: i.status == :pending and i.kind == :transfer and i.amount in ^amounts,
        preload: :bank_account
    )
  end

  defp find(state, candidates, mirror) do
    case Enum.find(candidates, &same_payment?(&1, mirror)) do
      nil -> nil
      found -> {state, found}
    end
  end

  defp same_payment?(candidate, mirror) do
    candidate.bank_account_id != mirror.bank_account_id and
      Decimal.equal?(candidate.amount, mirror.amount) and
      abs(Date.diff(candidate.date, mirror.date)) <= @window_days
  end
end
