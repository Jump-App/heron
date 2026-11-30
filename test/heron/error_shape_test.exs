defmodule Heron.ErrorShapeTest do
  use ExUnit.Case, async: true

  alias Heron.ErrorShape

  defmodule Filter do
    use Ecto.Schema

    embedded_schema do
      field :pattern, {:array, :string}
    end
  end

  defp changeset_with_error do
    %Filter{}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.add_error(:pattern, "is invalid")
  end

  test "reduces a changeset to its error field names" do
    assert %{"kind" => "changeset[pattern]"} = ErrorShape.build(changeset_with_error())
  end

  test "keeps changeset values out of the shape" do
    changeset =
      %Filter{}
      |> Ecto.Changeset.change(%{pattern: ["alice@example.com"]})
      |> Ecto.Changeset.add_error(:pattern, "is invalid")

    refute changeset |> ErrorShape.build() |> inspect() |> String.contains?("alice@example.com")
  end

  test "reports a Postgres error by code and constraint" do
    error = %Postgrex.Error{postgres: %{code: :unique_violation, constraint: "users_email_index"}}

    assert %{"kind" => "postgres[unique_violation:users_email_index]"} = ErrorShape.build(error)
  end

  test "collapses a raw string, which may hold client data" do
    assert %{"kind" => "string"} = ErrorShape.build("failed for alice@example.com")
  end

  test "collapses a map, which may hold client data" do
    assert %{"kind" => "map"} = ErrorShape.build(%{"email" => "alice@example.com"})
  end

  test "passes an atom reason through" do
    assert %{"kind" => "no_trusted_redirect_hosts_configured"} =
             ErrorShape.build(:no_trusted_redirect_hosts_configured)
  end

  test "records how far into the run the failure happened" do
    assert ErrorShape.build(:boom, at_record: 12) == %{"kind" => "boom", "at_record" => 12}
  end

  test "never includes a record id" do
    refute Map.has_key?(ErrorShape.build(:boom, record_id: "jane@example.com"), "record_id")
  end

  test "records the lifecycle hook as a string so it survives JSON" do
    assert %{"hook" => "before_run"} = ErrorShape.build(:boom, hook: :before_run)
  end

  test "omits location fields that were not supplied" do
    assert ErrorShape.build(:boom) == %{"kind" => "boom"}
  end
end
