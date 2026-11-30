defmodule Mix.Tasks.Heron.StatusTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Heron.Status

  test "refuses arguments" do
    assert_raise Mix.Error, ~r/takes no arguments, got: --all/, fn -> Status.run(["--all"]) end
  end
end
