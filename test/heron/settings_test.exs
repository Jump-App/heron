defmodule Heron.SettingsTest do
  use Heron.DataCase, async: true

  alias Heron.Test.Fixtures.ZeroBatch

  test "a migration with a zero batch size can't start" do
    assert {:error, {:invalid_setting, :batch_size, 0}} = Heron.begin_migration(ZeroBatch)
    assert Heron.latest_run_for_timestamp(ZeroBatch.__migration_timestamp__()) == nil
  end

  test "a migration with a zero batch size can't dry-run" do
    assert {:error, {:invalid_setting, :batch_size, 0}} = Heron.dry_run(ZeroBatch)
  end

  test "a run of a migration with a zero batch size fails instead of completing" do
    {:ok, run} =
      Heron.create_run(%{migration_name: "ZeroBatch", migration_timestamp: ZeroBatch.__migration_timestamp__()})

    {:ok, run} = Heron.Runner.mark_running(run, fn _, _, _ -> :ok end)

    assert {:error, %Heron.Run{status: :failed} = failed, message} =
             Heron.Runner.execute_batch(ZeroBatch, run, fn _, _, _ -> :ok end)

    assert message =~ "batch_size must be a positive integer"
    assert failed.error["kind"] == "invalid_setting"
  end

  test "a literal zero batch size doesn't compile" do
    source = """
    defmodule Heron.SettingsTest.LiteralZero do
      use Heron.Migration, description: "x", batch_size: 0
      def query(_run), do: nil
      def migrate_batch(_records, _run), do: :ok
    end
    """

    assert_raise ArgumentError, ~r/:batch_size must be a positive integer/, fn ->
      Code.compile_string(source, "19700101000099_literal_zero.ex")
    end
  end

  test "an expression for the batch size compiles" do
    source = """
    defmodule Heron.SettingsTest.Expression do
      use Heron.Migration, description: "x", query_timeout_ms: to_timeout(minute: 2)
      def query(_run), do: nil
      def migrate_batch(_records, _run), do: :ok
    end
    """

    [{module, _}] = Code.compile_string(source, "19700101000098_expression.ex")
    on_exit(fn -> :code.purge(module) && :code.delete(module) end)

    assert module.query_timeout_ms() == 120_000
  end

  test "an expression for the throttle compiles" do
    source = """
    defmodule Heron.SettingsTest.ThrottleExpression do
      use Heron.Migration, description: "x", throttle_ms: to_timeout(second: 1)
      def query(_run), do: nil
      def migrate_batch(_records, _run), do: :ok
    end
    """

    [{module, _}] = Code.compile_string(source, "19700101000097_throttle_expression.ex")
    on_exit(fn -> :code.purge(module) && :code.delete(module) end)

    assert module.throttle_ms() == 1_000
  end

  test "a literal zero throttle doesn't compile" do
    source = """
    defmodule Heron.SettingsTest.ZeroThrottle do
      use Heron.Migration, description: "x", throttle_ms: 0
      def query(_run), do: nil
      def migrate_batch(_records, _run), do: :ok
    end
    """

    assert_raise ArgumentError, ~r/requires a positive :throttle_ms/, fn ->
      Code.compile_string(source, "19700101000096_zero_throttle.ex")
    end
  end
end
