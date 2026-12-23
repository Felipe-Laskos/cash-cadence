defmodule CashCadenceWeb.LayoutsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  defp flash_group(flash) do
    CashCadenceWeb.Layouts.flash_group(%{__changed__: nil, id: "flash-group", flash: flash})
    |> rendered_to_string()
    |> LazyHTML.from_fragment()
  end

  defp autohide(document, id) do
    document
    |> LazyHTML.query("##{id}")
    |> LazyHTML.attribute("data-autohide")
  end

  defp attribute(document, selector, name),
    do: document |> LazyHTML.query(selector) |> LazyHTML.attribute(name)

  test "simple notices leave quickly and important ones give time to read" do
    document =
      flash_group(%{"info" => "Salvo.", "warning" => "Confira.", "error" => "Deu ruim."})

    assert autohide(document, "flash-info") == ["5000"]
    assert autohide(document, "flash-warning") == ["20000"]
    assert autohide(document, "flash-error") == ["20000"]
  end

  test "important notices close only through their button" do
    document =
      flash_group(%{"info" => "Salvo.", "warning" => "Confira.", "error" => "Deu ruim."})

    assert [_] = attribute(document, "#flash-info", "phx-click")
    assert attribute(document, "#flash-warning", "phx-click") == []
    assert attribute(document, "#flash-error", "phx-click") == []

    for id <- ["flash-info", "flash-warning", "flash-error"] do
      assert [dismiss] = attribute(document, "##{id}-close", "phx-click")
      assert dismiss =~ "lv:clear-flash"
      assert attribute(document, "##{id}", "data-dismiss") == [dismiss]
    end
  end

  test "connection warnings stay until the connection is back" do
    document = flash_group(%{})

    assert autohide(document, "client-error") == []
    assert autohide(document, "server-error") == []
  end
end
