defmodule Heron.Messages do
  @moduledoc false

  def friendly_count_error_message(:count_timeout) do
    "Counting records before starting timed out. Consider increasing " <>
      "query_timeout_ms or using a more selective query for this migration."
  end

  def friendly_count_error_message(:count_unavailable) do
    "Counting records before starting failed: the database is unavailable."
  end

  def friendly_count_error_message({:count_failed, message}) do
    "Counting records before starting failed: #{message}"
  end

  def friendly_count_error_message({:start_failed, message}) do
    "Failed to start migration: #{message}"
  end

  def friendly_count_error_message(:superseded) do
    "A newer run of this migration started meanwhile; reload to see it."
  end

  def friendly_count_error_message({:dependencies_unreadable, names}) do
    "Can't tell whether #{Enum.join(names, ", ")} depend on this migration: their dependencies/0 failed."
  end

  def friendly_count_error_message({:unreadable_dependencies, message}) do
    "This migration's dependencies/0 failed: #{message}"
  end

  def friendly_count_error_message(:not_registered) do
    "This module isn't a registered migration; it must be directly under a configured namespace."
  end

  def friendly_count_error_message({:invalid_setting, :batches_to_verify, value}) do
    "batches_to_verify must be a positive integer or nil, got: #{inspect(value)}"
  end

  def friendly_count_error_message({:missing_verify, batches}) do
    "batches_to_verify is #{batches}, but this migration doesn't implement verify/1"
  end

  def friendly_count_error_message({:invalid_setting, key, value}) do
    "#{key} must be a positive integer, got: #{inspect(value)}"
  end

  def friendly_count_error_message({:invalid_metadata, message}) do
    "Metadata must be a map that can be stored as JSON: #{message}"
  end

  def friendly_count_error_message({:invalid_origin, message}) do
    "Origin must be a map that can be stored as JSON: #{message}"
  end

  def friendly_count_error_message({:dependents_not_reversible, names}) do
    "#{Enum.join(names, ", ")} can't be reverted and #{if length(names) == 1, do: "depends", else: "depend"} " <>
      "on this migration. Pass allow_irreversible_dependents: true to revert it anyway."
  end

  def friendly_count_error_message({:before_run_failed, reason}) do
    "before_run failed: #{inspect(reason)}"
  end

  def friendly_count_error_message({:oban_repo_mismatch, oban_repo, repo}) do
    "Oban uses #{inspect(oban_repo)}, but Heron is configured with #{inspect(repo)}. Oban must use Heron's repo."
  end

  def friendly_count_error_message({:enqueue_failed, _reason}) do
    "Failed to enqueue the migration job. Try again, or check Oban."
  end

  def friendly_count_error_message(other) do
    "Failed to start migration: #{inspect(other)}"
  end

  @spec format_db_error(Exception.t() | {Exception.t(), list()} | term()) :: String.t()
  def format_db_error({%Postgrex.Error{} = error, _stacktrace}), do: format_db_error(error)
  def format_db_error({%DBConnection.ConnectionError{} = error, _stacktrace}), do: format_db_error(error)

  def format_db_error(%Postgrex.Error{} = error) do
    case classify_db_error(error) do
      :timeout ->
        "Database query timed out. Consider increasing query_timeout_ms or " <>
          "reducing batch_size for this migration."

      :query_failed ->
        "Database query failed: " <> Exception.message(error)
    end
  end

  def format_db_error(%DBConnection.ConnectionError{} = error) do
    case classify_db_error(error) do
      :timeout ->
        "Database query timed out. Consider increasing query_timeout_ms or " <>
          "reducing batch_size for this migration."

      :unavailable ->
        "Database connection failed: " <> Exception.message(error)
    end
  end

  def format_db_error(other), do: inspect(other)

  # SQLSTATE 57014 (:query_canceled) is raised both by Heron's own query timeouts and by server-side
  # cancels (pg_cancel_backend, statement_timeout). They can't be told apart, so both count as a
  # timeout.
  def classify_db_error(%Postgrex.Error{postgres: %{code: :query_canceled}}), do: :timeout
  def classify_db_error(%Postgrex.Error{}), do: :query_failed

  def classify_db_error(%DBConnection.ConnectionError{reason: reason}) when reason in [:timeout, :queue_timeout],
    do: :timeout

  def classify_db_error(%DBConnection.ConnectionError{}), do: :unavailable
end
