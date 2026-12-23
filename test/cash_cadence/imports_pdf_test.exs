defmodule CashCadence.ImportsPDFTest do
  use CashCadence.DataCase, async: false

  import CashCadence.LedgerFixtures

  alias CashCadence.{Classifier, Imports, Ledger}

  @fixtures Path.expand("../support/fixtures/imports", __DIR__)

  defp fixture(name), do: Path.join(@fixtures, name)

  describe "ingest_file/2 with Itaú PDFs" do
    @describetag :pdftotext

    test "creates a PDF batch, keeps the extracted text and links the only matching Itaú account" do
      account = bank_account_fixture(%{name: "Itaú conta", bank: :itau, kind: :checking})
      bank_account_fixture(%{name: "Itaú cartão", bank: :itau, kind: :credit_card})

      assert {:ok, batch} = Imports.ingest_file(fixture("itau_extrato.pdf"), source: :cli)
      assert batch.format == :pdf
      assert batch.bank == :itau
      assert batch.account_kind == :checking
      assert batch.bank_account_id == account.id
      assert batch.raw_text =~ "SALDO DO DIA"
      assert batch.warnings == []
      assert batch.counts["total"] == 7
      assert batch.counts["transfers"] == 1
      assert Ledger.get_bank_account_by_name("Itaú conta").external_ref == "0001/12345-6"
      assert Ledger.get_bank_account_by_name("Itaú cartão").external_ref == nil

      items = Imports.list_inbox()
      card_payment = Enum.find(items, &(&1.description == "Fatura do cartão: Banco Exemplo"))
      assert card_payment.kind == :transfer
      refute "uncategorized" in card_payment.flags

      bakery = Enum.find(items, &(&1.description == "Pix QR: PADARIA EXEMPLO"))
      assert bakery.date == ~D[2026-05-18]
      assert bakery.posted_on == ~D[2026-05-20]
      assert bakery.competence == ~D[2026-05-01]
      assert bakery.bank_account_id == account.id
    end

    test "persists reconciliation warnings and leaves the account open when none matches" do
      assert {:ok, batch} = Imports.ingest_file(fixture("itau_extrato_divergente.pdf"))
      assert [warning] = batch.warnings
      assert warning =~ "Saldo de 20/05/2026 não bate"
      assert batch.bank_account_id == nil
      assert Imports.count_pending() == 7
    end

    test "warns when the file covers a period already imported for the account" do
      bank_account_fixture(%{name: "Itaú conta", bank: :itau, kind: :checking})

      assert {:ok, first} = Imports.ingest_file(fixture("itau_extrato.pdf"))
      assert {:ok, second} = Imports.ingest_file(fixture("itau_extrato_divergente.pdf"))

      refute Enum.any?(first.warnings, &(&1 =~ "já veio no arquivo"))

      assert warning = Enum.find(second.warnings, &(&1 =~ "já veio no arquivo"))
      assert warning =~ "01/05/2026 a 31/05/2026"
      assert warning =~ first.file_name
    end

    test "flags lines that are already waiting in the inbox from another file" do
      assert {:ok, first} = Imports.ingest_file(fixture("itau_extrato.pdf"))
      assert {:ok, second} = Imports.ingest_file(fixture("itau_extrato_divergente.pdf"))

      assert second.counts["new"] == 7
      assert second.counts["duplicates"] == 0

      repeated = Enum.filter(Imports.list_inbox(), &("possible_duplicate" in &1.flags))
      assert length(repeated) == 7
      assert Enum.all?(repeated, &(&1.batch_id == second.id))

      refute Enum.any?(
               Imports.list_inbox(),
               &(&1.batch_id == first.id and "possible_duplicate" in &1.flags)
             )
    end

    test "reads the layout with a description column" do
      account = bank_account_fixture(%{name: "Itaú conta", bank: :itau, kind: :checking})

      assert {:ok, batch} = Imports.ingest_file(fixture("itau_extrato_colunas.pdf"))
      assert batch.bank == :itau
      assert batch.account_kind == :checking
      assert batch.bank_account_id == account.id
      assert batch.warnings == []
      assert batch.counts["total"] == 10
      assert Decimal.equal?(batch.statement_balance, Decimal.new("1093.00"))
    end

    test "recognizes the account when the bank drops the leading zero of its number" do
      account = bank_account_fixture(%{name: "Itaú conta", bank: :itau, kind: :checking})
      {:ok, _} = Ledger.update_bank_account(account, %{external_ref: "0001/012345-6"})

      assert {:ok, batch} = Imports.ingest_file(fixture("itau_extrato_colunas.pdf"))
      assert batch.bank_account_id == account.id
      assert Ledger.get_bank_account!(account.id).external_ref == "0001/012345-6"
    end

    test "does not mistake another account for the one in the file" do
      account = bank_account_fixture(%{name: "Itaú conta", bank: :itau, kind: :checking})
      {:ok, _} = Ledger.update_bank_account(account, %{external_ref: "0001/912345-6"})

      assert {:ok, batch} = Imports.ingest_file(fixture("itau_extrato_colunas.pdf"))
      assert batch.bank_account_id == nil
    end

    test "sending a file again replaces the batch that came in without an account" do
      assert {:ok, orphan} = Imports.ingest_file(fixture("itau_extrato_colunas.pdf"))
      assert orphan.bank_account_id == nil

      assert {:error, {:already_imported, _}} =
               Imports.ingest_file(fixture("itau_extrato_colunas.pdf"))

      account = bank_account_fixture(%{name: "Itaú conta", bank: :itau, kind: :checking})
      assert {:ok, batch} = Imports.ingest_file(fixture("itau_extrato_colunas.pdf"))
      assert batch.bank_account_id == account.id
      assert Imports.count_pending() == 10
      assert Enum.all?(Imports.list_inbox(), &(&1.batch_id == batch.id))

      assert {:error, {:already_imported, _}} =
               Imports.ingest_file(fixture("itau_extrato_colunas.pdf"))
    end

    test "keeps a batch without account once any of its items was reviewed" do
      assert {:ok, _batch} = Imports.ingest_file(fixture("itau_extrato_colunas.pdf"))
      [item | _] = Imports.list_inbox()
      {:ok, _} = Imports.ignore(item)

      bank_account_fixture(%{name: "Itaú conta", bank: :itau, kind: :checking})

      assert {:error, {:already_imported, _}} =
               Imports.ingest_file(fixture("itau_extrato_colunas.pdf"))

      assert Imports.count_pending() == 9
    end

    test "suggests in the new layout the category learned from the older one" do
      food = category_fixture(%{name: "Padaria"})
      :ok = Classifier.learn("PIX QRS PADARIA EXE", food.id)

      assert {:ok, _batch} = Imports.ingest_file(fixture("itau_extrato_colunas.pdf"))

      bakery = Enum.find(Imports.list_inbox(), &(&1.description == "Pix QR: PADARIA EXEMPLO"))
      assert bakery.suggested_category_id == food.id
      refute "uncategorized" in bakery.flags

      other = category_fixture(%{name: "Lanches"})
      :ok = Classifier.learn(bakery.normalized_description, other.id)
      Imports.reclassify_pending()

      assert Imports.get_item!(bakery.id).suggested_category_id == other.id
    end

    test "flags lines already imported from the older layout" do
      bank_account_fixture(%{name: "Itaú conta", bank: :itau, kind: :checking})

      assert {:ok, _older} = Imports.ingest_file(fixture("itau_extrato.pdf"))
      assert {:ok, newer} = Imports.ingest_file(fixture("itau_extrato_colunas.pdf"))

      repeated =
        for item <- Imports.list_inbox(),
            item.batch_id == newer.id and "possible_duplicate" in item.flags,
            do: item.description

      assert Enum.sort(repeated) == [
               "Fatura do cartão: BANCO EXEMPLO",
               "Pix: CLIENTE EXEMPLO COMERCIO LTDA",
               "Rendimento da conta"
             ]
    end

    test "reads the card statement and approves an installment with the statement month" do
      assert {:ok, batch} = Imports.ingest_file(fixture("itau_fatura.pdf"))
      assert batch.account_kind == :credit_card
      assert Decimal.equal?(batch.statement_balance, Decimal.new("358.00"))
      assert batch.period_end == ~D[2026-05-30]

      workshop = Enum.find(Imports.list_inbox(), &(&1.description == "OficinaExemplo (3/3)"))
      assert workshop.date == ~D[2026-03-16]
      assert workshop.competence == ~D[2026-05-01]
      assert workshop.payload["bank_category"] == "serviços"

      assert {:ok, transaction} = Imports.approve(workshop, %{"category_name" => "Carro"})
      assert transaction.competence == ~D[2026-05-01]
      assert transaction.date == ~D[2026-03-16]
      assert transaction.source == :import
    end

    test "a purchase is not turned into a transfer when the invoice payment has the same amount" do
      checking = bank_account_fixture(%{name: "Conta", bank: :itau, kind: :checking})
      bank_account_fixture(%{name: "Cartão", bank: :itau, kind: :credit_card})

      payment =
        transaction_fixture(%{
          date: ~D[2026-05-06],
          kind: :transfer,
          amount: "150.00",
          bank_account_id: checking.id
        })

      assert {:ok, _batch} = Imports.ingest_file(fixture("itau_fatura.pdf"))

      items = Imports.list_inbox()
      purchase = Enum.find(items, &(&1.raw_description =~ "ASSINATURAEXEMPLO"))
      invoice_payment = Enum.find(items, &(&1.description == "Pagamento da fatura"))

      assert purchase.kind == :expense
      refute "transfer" in purchase.flags
      assert invoice_payment.kind == :transfer
      assert invoice_payment.counterpart_transaction_id == payment.id
      assert "settled" in invoice_payment.flags
      refute "settled" in purchase.flags
    end

    test "installments of the same purchase are not read as duplicates of each other" do
      card = bank_account_fixture(%{name: "Cartão", bank: :itau, kind: :credit_card})

      transaction_fixture(%{
        date: ~D[2026-03-16],
        kind: :expense,
        amount: "208.00",
        bank_account_id: card.id,
        normalized_description: "OFICINAEXEMPLO",
        fingerprint:
          Imports.fingerprint(card.id, ~D[2026-03-16], Decimal.new("208.00"), "OFICINAEXEMPLO")
      })

      assert {:ok, _batch} = Imports.ingest_file(fixture("itau_fatura.pdf"))

      workshop = Enum.find(Imports.list_inbox(), &(&1.description == "OficinaExemplo (3/3)"))
      refute "possible_duplicate" in workshop.flags
    end

    test "rejects PDFs it does not know without creating a batch" do
      assert {:error, {:unknown_layout, _text}} = Imports.ingest_file(fixture("outro.pdf"))
      assert Imports.list_batches() == []
    end
  end

  describe "transfers between own accounts still in the inbox" do
    test "marks both pending items as transfer when the amounts mirror each other" do
      nubank = bank_account_fixture(%{name: "Nubank PJ", bank: :nubank, kind: :checking})
      itau = bank_account_fixture(%{name: "Itaú conta", bank: :itau, kind: :checking})

      assert {:ok, _batch} =
               Imports.ingest_file(fixture("nubank_conta.ofx"), bank_account_id: nubank.id)

      tax = Enum.find(Imports.list_inbox(), &Decimal.equal?(&1.amount, Decimal.new("390.00")))
      assert tax.kind == :expense

      csv =
        "Data,Valor,Identificador,Descrição\n" <>
          "12/05/2026,390.00,99999999-9999-9999-9999-999999999999,Transferência recebida pelo Pix - CLIENTE EXEMPLO - 000.000.000-00 - BANCO EXEMPLO\n"

      assert {:ok, batch} = Imports.ingest_binary(csv, "itau.csv", bank_account_id: itau.id)
      assert batch.counts["transfers"] == 1

      [incoming] = Imports.list_inbox(%{batch_id: batch.id})
      assert incoming.kind == :transfer
      assert "transfer" in incoming.flags
      assert incoming.payload["counterpart_item_id"] == tax.id

      tax = Imports.get_item!(tax.id)
      assert tax.kind == :transfer
      assert "transfer" in tax.flags
      refute "uncategorized" in tax.flags
    end
  end
end
