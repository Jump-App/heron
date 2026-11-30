defmodule Heron.SampleTest do
  use ExUnit.Case, async: true

  alias Heron.Sample

  test "shows printable text as it is" do
    assert Sample.text("hello") == "hello"
  end

  test "shows raw uuid bytes as the uuid" do
    uuid = Ecto.UUID.generate()

    assert uuid |> Ecto.UUID.dump!() |> Sample.text() == uuid
  end

  test "shows other binary data as hex" do
    assert Sample.text(<<0, 255, 16>>) == "\\x00ff10"
  end

  test "shows structured values" do
    assert Sample.text(%{"k" => "v"}) == ~s(%{"k" => "v"})
    assert Sample.text({1, "a"}) == ~s({1, "a"})
    assert Sample.text(Decimal.new("1.50")) == "1.50"
    assert Sample.text(~D[2026-01-02]) == "2026-01-02"
  end

  test "a schema struct's columns leave out its metadata and unloaded associations" do
    record = %Heron.Run{id: 1, migration_name: "Noop"}
    columns = Sample.columns(record)

    assert hd(columns) == :id
    assert :migration_name in columns
    refute :__meta__ in columns
    refute :log_entries in columns
  end
end
