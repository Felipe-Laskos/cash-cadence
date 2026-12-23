defmodule CashCadence.Imports.Parsers.PDF.ItauColumns do
  @moduledoc false

  alias CashCadence.Imports.{BrFormat, Raw}
  alias CashCadence.Money

  @header ~r/data\s+lançamentos\s+descrição\s+valor/iu
  @dated ~r/^(\s*)(\d{2}\/\d{2}\/\d{4})(?=\s|$)(.*)$/u
  @column ~r/\S+(?: \S+)*/u
  @amount ~r/^-?[\d.]*\d,\d{2}$/
  @date_width 10
  @tolerance 2
  @legacy_qr_width 11
  @legacy_transfer_width 7

  def recognizes?(text) when is_binary(text), do: Regex.match?(@header, text)

  def read(text) when is_binary(text) do
    state =
      text
      |> String.split(~r/\r?\n/)
      |> Enum.reduce(%{row: nil, transactions: [], balances: [], unknown: []}, &read_line/2)
      |> close_row()

    {state.transactions, state.balances, state.unknown}
  end

  def to_raw(%{posted_on: date, signed: signed, label: label, party: party}) do
    %Raw{
      date: date,
      posted_on: date,
      amount: Decimal.abs(signed),
      kind: kind(label, party, signed),
      raw_description: join([label, party]),
      description: humanize(label, party),
      payload:
        put_legacy(
          %{
            "signed_amount" => Decimal.to_string(signed, :normal),
            "effective_date" => Date.to_iso8601(date)
          },
          legacy_description(label, party)
        )
    }
  end

  defp read_line(line, state) do
    case Regex.run(@dated, line) do
      [_, indent, date, rest] ->
        padding = String.duplicate(" ", String.length(indent) + @date_width)
        state |> close_row() |> open_row(BrFormat.date(date), columns(padding <> rest), line)

      nil ->
        continue_row(state, columns(line))
    end
  end

  defp open_row(state, {:ok, date}, columns, line) do
    {amounts, texts} = Enum.split_with(columns, &amount?/1)

    case {texts, amounts} do
      {[], [amount]} -> add_balance(state, date, amount)
      {[{_, "SALDO" <> _}], [amount]} -> add_balance(state, date, amount)
      {[label | party], [amount]} -> %{state | row: new_row(date, label, party, amount)}
      _ -> add_unknown(state, line)
    end
  end

  defp open_row(state, _error, _columns, line), do: add_unknown(state, line)

  defp continue_row(%{row: nil} = state, _columns), do: state
  defp continue_row(state, []), do: state

  defp continue_row(%{row: row} = state, [{position, _} | _] = columns) do
    if position < row.label_at - @tolerance or Enum.any?(columns, &amount?/1),
      do: close_row(state),
      else: %{state | row: Enum.reduce(columns, row, &append/2)}
  end

  defp append({position, text}, %{party_at: party_at} = row)
       when is_integer(party_at) and position >= party_at - @tolerance,
       do: %{row | party: [text | row.party]}

  defp append({_position, text}, row), do: %{row | label: [text | row.label]}

  defp new_row(date, {label_at, label}, party, {_, amount}) do
    %{
      posted_on: date,
      signed: money(amount),
      label: [label],
      label_at: label_at,
      party: party |> Enum.map(&elem(&1, 1)) |> Enum.reverse(),
      party_at: with([{position, _} | _] <- party, do: position)
    }
  end

  defp close_row(%{row: nil} = state), do: state

  defp close_row(%{row: row} = state) do
    transaction = %{
      posted_on: row.posted_on,
      signed: row.signed,
      label: row.label |> Enum.reverse() |> join(),
      party: row.party |> Enum.reverse() |> join()
    }

    %{state | row: nil, transactions: [transaction | state.transactions]}
  end

  defp add_balance(state, date, {_, amount}),
    do: %{state | balances: [%{date: date, amount: money(amount)} | state.balances]}

  defp add_unknown(state, line), do: %{state | unknown: [String.trim(line) | state.unknown]}

  defp columns(line) do
    @column
    |> Regex.scan(line, return: :index)
    |> Enum.map(fn [{start, length}] ->
      {line |> binary_part(0, start) |> String.length(), binary_part(line, start, length)}
    end)
  end

  defp amount?({_position, text}), do: Regex.match?(@amount, text)

  defp money(text) do
    {:ok, amount} = Money.parse(text)
    amount
  end

  defp join(parts), do: parts |> Enum.reject(&(&1 == "")) |> Enum.join(" ")

  defp kind("PAGAMENTO DE FATURA" <> _, _party, _signed), do: :transfer
  defp kind(_label, "FATURA PAGA" <> _, _signed), do: :transfer

  defp kind(_label, _party, signed),
    do: if(Decimal.negative?(signed), do: :expense, else: :income)

  defp humanize("RENDIMENTOS" <> _, _party), do: "Rendimento da conta"
  defp humanize(label, ""), do: label
  defp humanize("PAGAMENTO DE PIX QR" <> _, party), do: "Pix QR: " <> party
  defp humanize("PIX DEVOLVIDO" <> _, party), do: "Pix devolvido: " <> party
  defp humanize("PIX " <> _, party), do: "Pix: " <> party
  defp humanize(_label, "FATURA PAGA " <> card), do: "Fatura do cartão: " <> card
  defp humanize(label, party), do: join([label, party])

  defp legacy_description(_label, ""), do: nil

  defp legacy_description("PAGAMENTO DE PIX QR" <> _, party),
    do: "PIX QRS " <> cut(party, @legacy_qr_width)

  defp legacy_description(label, party) when label in ["PIX ENVIADO", "PIX RECEBIDO"],
    do: "PIX TRANSF " <> cut(party, @legacy_transfer_width)

  defp legacy_description("RENDIMENTOS" <> _, party), do: party
  defp legacy_description("PAGAMENTO DE FATURA" <> _, party), do: party
  defp legacy_description(_label, _party), do: nil

  defp cut(text, width), do: text |> String.slice(0, width) |> String.trim()

  defp put_legacy(payload, nil), do: payload
  defp put_legacy(payload, legacy), do: Map.put(payload, "legacy_description", legacy)
end
