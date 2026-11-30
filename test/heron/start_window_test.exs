defmodule Heron.StartWindowTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Heron.StartWindow

  test "nil is always open" do
    assert StartWindow.open?(nil, ~U[2026-09-30 12:00:00Z])
  end

  test "asks the configured window module" do
    refute StartWindow.open?(:off_peak, ~U[2026-09-30 12:00:00Z])
    assert StartWindow.open?(:off_peak, ~U[2026-09-30 20:00:00Z])
  end

  test "treats an unconfigured window as closed" do
    log = capture_log(fn -> refute StartWindow.open?(:missing, ~U[2026-09-30 20:00:00Z]) end)
    assert log =~ ":missing is not configured"
  end
end
