defmodule Heron.Web.DashboardLiveTest do
  use Heron.DataCase, async: true

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Heron.Test.Fixtures.NonReversibleChild
  alias Heron.Test.Fixtures.Noop
  alias Heron.Test.Fixtures.Reversible
  alias Heron.Test.Fixtures.ReversibleParent

  @endpoint Heron.Test.Endpoint

  defp conn(role \\ nil) do
    conn = build_conn()
    if role, do: Plug.Test.init_test_session(conn, %{"role" => role}), else: conn
  end

  defp row_selector(module), do: "[data-qa='heron-migration-#{module.__migration_timestamp__()}']"

  defp row(view, module), do: element(view, row_selector(module))

  defp click(view, module, label), do: view |> element(row_selector(module) <> " button", label) |> render_click()

  defp complete!(module) do
    {:ok, run} = Heron.start_migration(module)
    :ok = Heron.Runner.run(module, run)
  end

  test "lists incomplete migrations" do
    {:ok, view, _html} = live(conn(), "/open")

    assert has_element?(row(view, Noop))
  end

  test "starts a migration" do
    {:ok, view, _html} = live(conn(), "/open")

    click(view, Noop, "Start")

    assert render(view) =~ "Started Noop."
    assert %Heron.Run{status: :pending} = Heron.latest_run_for_timestamp(Noop.__migration_timestamp__())
    assert_enqueued(worker: Heron.Jobs.FinalizeRun)
  end

  test "shows completed migrations under the completed filter" do
    complete!(Noop)

    {:ok, view, _html} = live(conn(), "/open?status=completed")

    assert has_element?(row(view, Noop))
  end

  test "puts the host's style nonce on the bundled stylesheet" do
    {:ok, _view, html} = live(build_conn(), "/nonced")

    assert html =~ ~s(<style nonce="test-nonce">)
  end

  test "draws progress with a class rather than an inline style" do
    {:ok, run} = Heron.begin_migration(Noop)
    {:ok, _run} = Heron.update_run(run, %{status: :running, total_count: 10, records_processed: 4})

    {:ok, view, html} = live(conn(), "/open")

    assert has_element?(view, "[data-qa='heron-active-run'] .h\\:w-\\[40\\%\\]")
    refute html =~ "style="
  end

  test "shows a running migration in the active run card" do
    {:ok, _run} = Heron.begin_migration(Noop)

    {:ok, view, _html} = live(conn(), "/open")

    assert has_element?(view, "[data-qa='heron-active-run']", "Noop")
  end

  test "asks for confirmation before stopping" do
    {:ok, run} = Heron.begin_migration(Noop)
    {:ok, view, _html} = live(conn(), "/open")

    click(view, Noop, "Stop")

    assert has_element?(view, "[data-qa='heron-confirm']", "Stop Noop?")
    assert %Heron.Run{status: :pending} = Heron.get_run(run.id)
  end

  test "stops a running migration once confirmed" do
    {:ok, run} = Heron.begin_migration(Noop)
    {:ok, view, _html} = live(conn(), "/open")

    click(view, Noop, "Stop")
    view |> element("[data-qa='heron-confirm'] button", "Stop") |> render_click()

    assert %Heron.Run{status: :stopped} = Heron.get_run(run.id)
    refute has_element?(view, "[data-qa='heron-confirm']")
  end

  test "reports a resume of a run that can't be resumed instead of crashing" do
    complete!(Noop)
    run = Heron.latest_run_for_timestamp(Noop.__migration_timestamp__())
    {:ok, view, _html} = live(conn(), "/open")

    render_click(view, "resume", %{"run_id" => to_string(run.id)})

    assert render(view) =~ "Could not resume Noop: not resumable."
    assert %Heron.Run{status: :completed} = Heron.get_run(run.id)
  end

  test "leaves the migration running when the confirmation is cancelled" do
    {:ok, run} = Heron.begin_migration(Noop)
    {:ok, view, _html} = live(conn(), "/open")

    click(view, Noop, "Stop")
    view |> element("[data-qa='heron-confirm'] button", "Cancel") |> render_click()

    refute has_element?(view, "[data-qa='heron-confirm']")
    assert %Heron.Run{status: :pending} = Heron.get_run(run.id)
  end

  test "cancels the confirmation on Escape" do
    {:ok, _run} = Heron.begin_migration(Noop)
    {:ok, view, _html} = live(conn(), "/open")

    click(view, Noop, "Stop")
    view |> element("[data-qa='heron-confirm']") |> render_keydown(%{"key" => "Escape"})

    refute has_element?(view, "[data-qa='heron-confirm']")
  end

  test "reverts a completed reversible migration once confirmed" do
    create(Heron.Run,
      migration_name: "Reversible",
      migration_timestamp: Reversible.__migration_timestamp__(),
      status: :completed
    )

    {:ok, view, _html} = live(conn(), "/open?status=completed")

    click(view, Reversible, "Revert")
    assert %Heron.Run{direction: :forward} = Heron.latest_run_for_timestamp(Reversible.__migration_timestamp__())
    view |> element("[data-qa='heron-confirm'] button", "Revert") |> render_click()

    assert %Heron.Run{direction: :reverse, status: :pending} =
             Heron.latest_run_for_timestamp(Reversible.__migration_timestamp__())
  end

  test "offers to revert anyway when a dependent that can't be reverted is applied" do
    for module <- [ReversibleParent, NonReversibleChild] do
      create(Heron.Run,
        migration_name: Heron.Util.short_name(module),
        migration_timestamp: module.__migration_timestamp__(),
        status: :completed
      )
    end

    {:ok, view, _html} = live(conn(), "/open?status=completed")
    click(view, ReversibleParent, "Revert")
    view |> element("[data-qa='heron-confirm'] button", "Revert") |> render_click()

    assert has_element?(view, "[data-qa='heron-confirm']", "NonReversibleChild can't be reverted")

    view |> element("[data-qa='heron-confirm'] button", "Revert anyway") |> render_click()

    assert %Heron.Run{direction: :reverse, status: :pending} =
             Heron.latest_run_for_timestamp(ReversibleParent.__migration_timestamp__())
  end

  test "dry-runs a migration and shows the result in its details" do
    {:ok, view, _html} = live(conn(), "/open")

    click(view, Noop, "Dry run")
    render_async(view)

    assert_patch(view, "/open?m=#{Noop.__migration_timestamp__()}")
    assert has_element?(view, "[data-qa='heron-dry-run']", "records would be migrated")
  end

  test "shows uuid ids in a dry run's sample as uuids" do
    Repo.query!("CREATE TABLE heron_uuid_records (id uuid PRIMARY KEY, visits integer NOT NULL DEFAULT 0)")
    %{rows: [[uuid]]} = Repo.query!("INSERT INTO heron_uuid_records (id) VALUES (gen_random_uuid()) RETURNING id::text")
    {:ok, view, _html} = live(conn(), "/open")

    click(view, Heron.Test.Fixtures.UuidIds, "Dry run")
    render_async(view)

    assert has_element?(view, "[data-qa='heron-dry-run']", uuid)
  end

  test "shows a dry run that raises as an error instead of crashing" do
    {:ok, view, _html} = live(conn(), "/open")

    click(view, Heron.Test.Fixtures.QueryRaises, "Dry run")
    render_async(view)

    assert has_element?(view, "[data-qa='heron-dry-run']", "Dry run failed: query exploded")
  end

  test "shows a dry run that throws as an error instead of crashing" do
    {:ok, view, _html} = live(conn(), "/open")

    click(view, Heron.Test.Fixtures.QueryThrows, "Dry run")
    render_async(view)

    assert has_element?(view, "[data-qa='heron-dry-run']", "Dry run failed: throw: :query_threw")
  end

  test "filters migrations by search" do
    {:ok, view, _html} = live(conn(), "/open")

    view |> element("#heron-search") |> render_change(%{"q" => "reverted"})

    assert_patch(view, "/open?q=reverted")
    assert has_element?(row(view, Reversible))
    refute has_element?(row(view, Noop))
  end

  describe "details drawer" do
    test "opens from the URL" do
      {:ok, view, _html} = live(conn(), "/open?m=#{Noop.__migration_timestamp__()}")

      assert has_element?(view, "[data-qa='heron-drawer']", "Test no-op migration that returns no records")
    end

    test "shows the latest run's log" do
      {:ok, run} = Heron.begin_migration(Noop)
      Heron.log(run, :warning, "Batch 3 took longer than expected")

      {:ok, view, _html} = live(conn(), "/open?m=#{Noop.__migration_timestamp__()}")

      assert has_element?(view, "[data-qa='heron-drawer']", "Batch 3 took longer than expected")
    end

    test "closes when the timestamp is removed from the URL" do
      {:ok, view, _html} = live(conn(), "/open?m=#{Noop.__migration_timestamp__()}")

      render_patch(view, "/open")

      refute has_element?(view, "[data-qa='heron-drawer']")
    end

    test "ignores an unknown timestamp" do
      {:ok, view, _html} = live(conn(), "/open?m=29991231235959")

      refute has_element?(view, "[data-qa='heron-drawer']")
    end
  end

  describe "with a resolver" do
    test "stops showing migrations once the user may no longer view them" do
      {:ok, permission} = Agent.start_link(fn -> true end)
      conn = Plug.Test.init_test_session(build_conn(), %{"permission" => permission})
      {:ok, view, _html} = live(conn, "/revocable?m=#{Noop.__migration_timestamp__()}")
      assert has_element?(view, "[data-qa='heron-drawer']")

      Agent.update(permission, fn _ -> false end)
      send(view.pid, :poll)

      html = render(view)
      assert html =~ "not allowed to view"
      refute html =~ "Noop"
    end

    test "doesn't mount when an on_mount hook halts" do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn(), "/halted")
    end

    test "can't be mounted without a resolver" do
      router =
        quote do
          defmodule Heron.Web.DashboardLiveTest.NoResolverRouter do
            use Phoenix.Router
            import Heron.Web.Router

            heron_dashboard("/dashboard")
          end
        end

      assert_raise ArgumentError, ~r/needs a :resolver/, fn -> Code.eval_quoted(router) end
    end

    test "refuses users the resolver does not allow to view" do
      {:ok, _view, html} = live(conn(), "/guarded")

      assert html =~ "not allowed to view"
      refute html =~ "Noop"
    end

    test "refuses actions to a user who may no longer view the dashboard" do
      {:ok, run} = Heron.begin_migration(Noop)
      {:ok, permission} = Agent.start_link(fn -> true end)
      conn = Plug.Test.init_test_session(build_conn(), %{"permission" => permission})
      {:ok, view, _html} = live(conn, "/revocable")

      Agent.update(permission, fn _ -> [:stop] end)
      render_click(view, "stop", %{"run_id" => to_string(run.id)})

      assert render(view) =~ "not allowed to view"
      assert %Heron.Run{status: :pending} = Heron.get_run(run.id)
    end

    test "offers viewers the migrations but no actions" do
      {:ok, run} = Heron.begin_migration(Noop)
      {:ok, view, _html} = live(conn("viewer"), "/guarded")

      assert has_element?(row(view, Noop))
      refute has_element?(view, row_selector(Noop) <> " button")
      refute has_element?(view, "[data-qa='heron-active-run'] button", "Stop")
      assert %Heron.Run{status: :pending} = Heron.get_run(run.id)
    end

    test "refuses a start a viewer sends anyway" do
      {:ok, view, _html} = live(conn("viewer"), "/guarded")

      render_click(view, "start", %{"timestamp" => Noop.__migration_timestamp__()})

      assert render(view) =~ "not allowed to start"
      assert Heron.latest_run_for_timestamp(Noop.__migration_timestamp__()) == nil
    end

    test "refuses a stop a viewer sends anyway, without asking to confirm it" do
      {:ok, run} = Heron.begin_migration(Noop)
      {:ok, view, _html} = live(conn("viewer"), "/guarded")

      render_click(view, "confirm", %{"action" => "stop", "run_id" => to_string(run.id)})

      assert render(view) =~ "not allowed to stop"
      refute has_element?(view, "[data-qa='heron-confirm']")
      assert %Heron.Run{status: :pending} = Heron.get_run(run.id)
    end

    test "refuses a dry run a viewer sends anyway" do
      {:ok, view, _html} = live(conn("viewer"), "/guarded")

      render_click(view, "dry_run", %{"timestamp" => Noop.__migration_timestamp__()})

      assert render(view) =~ "not allowed to dry_run"
    end

    test "lets admins act" do
      {:ok, view, _html} = live(conn("admin"), "/guarded")

      click(view, Noop, "Start")

      assert %Heron.Run{} = Heron.latest_run_for_timestamp(Noop.__migration_timestamp__())
    end
  end
end

defmodule Heron.Web.DashboardLiveDryRunTest do
  # Commits for real: the paused dry run holds its own connection, as it would in production, so the
  # page's queries need theirs. The paused dry run also reads this process from the application env.
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Ecto.Adapters.SQL.Sandbox
  alias Heron.Test.Fixtures.Noop
  alias Heron.Test.Fixtures.PausingDryRun
  alias Heron.TestRepo, as: Repo

  @endpoint Heron.Test.Endpoint
  @timestamps [Noop.__migration_timestamp__(), PausingDryRun.__migration_timestamp__()]

  defp clean, do: Repo.query!("DELETE FROM heron_runs WHERE migration_timestamp = ANY($1)", [@timestamps])

  setup do
    Sandbox.mode(Repo, :auto)
    Application.put_env(:heron, :pause_dry_run, self())
    clean()

    on_exit(fn ->
      clean()
      Application.delete_env(:heron, :pause_dry_run)
      Sandbox.mode(Repo, :manual)
    end)
  end

  defp row_button(view, module, label),
    do: element(view, "[data-qa='heron-migration-#{module.__migration_timestamp__()}'] button", label)

  test "keeps the page working while a dry run is running, then shows its result" do
    {:ok, _run} = Heron.begin_migration(Noop)
    {:ok, view, _html} = live(build_conn(), "/open")

    view |> row_button(PausingDryRun, "Dry run") |> render_click()
    assert_receive {:paused, dry_run}, 5_000

    assert has_element?(view, "[data-qa='heron-dry-run']", "Running the dry run")
    assert has_element?(row_button(view, PausingDryRun, "Running…"))
    view |> row_button(Noop, "Stop") |> render_click()
    assert has_element?(view, "[data-qa='heron-confirm']", "Stop Noop?")

    send(dry_run, :go)
    render_async(view)

    assert has_element?(view, "[data-qa='heron-dry-run']", "records would be migrated")
  end

  test "drops finished previews once the user may no longer dry-run" do
    {:ok, permission} = Agent.start_link(fn -> true end)
    conn = Plug.Test.init_test_session(build_conn(), %{"permission" => permission})
    {:ok, view, _html} = live(conn, "/revocable?m=#{PausingDryRun.__migration_timestamp__()}")

    view |> row_button(PausingDryRun, "Dry run") |> render_click()
    assert_receive {:paused, dry_run}, 5_000
    send(dry_run, :go)
    render_async(view)
    assert has_element?(view, "[data-qa='heron-dry-run']")

    Agent.update(permission, fn _ -> [:view] end)
    send(view.pid, :poll)

    refute has_element?(view, "[data-qa='heron-dry-run']")
    refute has_element?(row_button(view, PausingDryRun, "Dry run"))
  end

  test "doesn't show a dry run's result once the user may no longer see it" do
    {:ok, permission} = Agent.start_link(fn -> true end)
    conn = Plug.Test.init_test_session(build_conn(), %{"permission" => permission})
    {:ok, view, _html} = live(conn, "/revocable")

    view |> row_button(PausingDryRun, "Dry run") |> render_click()
    assert_receive {:paused, dry_run}, 5_000

    Agent.update(permission, fn _ -> false end)
    send(dry_run, :go)
    render_async(view)

    html = render(view)
    assert html =~ "not allowed to view"
    refute has_element?(view, "[data-qa='heron-dry-run']")
  end
end

defmodule Heron.Web.DashboardLiveOwnerTest do
  # ui: [show_owner?: ...] is application config, which async tests would see change under them.
  use Heron.DataCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Heron.Test.Migrations.Example

  @endpoint Heron.Test.Endpoint

  defp owner_selector, do: "[data-qa='heron-migration-#{Example.__migration_timestamp__()}'] [data-qa='heron-owner']"

  test "shows a migration's owner when ui: [show_owner?: true] is set" do
    Application.put_env(:heron, :ui, show_owner?: true)
    on_exit(fn -> Application.delete_env(:heron, :ui) end)

    {:ok, view, _html} = live(build_conn(), "/open")

    assert view |> element(owner_selector()) |> render() =~ "someone"
  end

  test "hides owners by default" do
    {:ok, view, _html} = live(build_conn(), "/open")

    refute has_element?(view, owner_selector())
  end
end
