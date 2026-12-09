defmodule SootAdmin.Actions do
  @moduledoc """
  The controls of the admin pages: buttons that run an existing action
  of a Soot resource as the signed-in user.

  | kind          | action         | resource action                          | confirm |
  |---------------|----------------|------------------------------------------|---------|
  | `device`      | `quarantine`   | `SootCore.device/0` `:quarantine`        |         |
  | `device`      | `unquarantine` | `SootCore.device/0` `:unquarantine`      |         |
  | `device`      | `retire`       | `SootCore.device/0` `:retire`            | yes     |
  | `certificate` | `revoke`       | `AshPki.certificate/0` `:revoke`         | yes     |
  | `stream`      | `pause`        | `SootTelemetry.stream_row/0` `:pause`    |         |
  | `stream`      | `resume`       | `SootTelemetry.stream_row/0` `:resume`   |         |

  The record is read and the action run with the actor you pass, so the
  resource policies decide: with the default policies an admin may act
  on the devices of their own tenant, and on any certificate or stream.
  Nothing here passes `authorize?: false`. Only the six pairs above are
  accepted; anything else a client sends is refused before a resource
  is touched.

  ## In a LiveView

      def mount(_params, _session, socket) do
        {:ok, SootAdmin.Actions.init(socket)}
      end

      def handle_event("soot_admin:" <> _ = event, params, socket) do
        socket =
          SootAdmin.Actions.handle_event(socket, event, params,
            actor: socket.assigns.current_user
          )

        {:noreply, reload(socket)}
      end

      ~H\"\"\"
      <SootAdmin.Actions.flash flash={@flash} />
      <SootAdmin.Actions.confirmation pending={@pending_action} />
      <SootAdmin.Actions.button kind="device" action="quarantine" id={@device.id} />
      <SootAdmin.Actions.button kind="device" action="retire" id={@device.id} name={@device.serial} />
      \"\"\"

  `button/1` of an action that needs confirming sends
  `soot_admin:ask`, which makes `confirmation/1` show what is about to
  happen (for `revoke`, with the reason to record); its Confirm button
  sends `soot_admin:run`. Other buttons send `soot_admin:run` directly.
  `handle_event/4` puts an `:info` or `:error` flash with the outcome;
  reload whatever the page shows afterwards. `flash/1` renders those
  two flash kinds for layouts that do not.

  `run/2` is the same thing without a socket:

      SootAdmin.Actions.run(actor, %{"kind" => "stream", "action" => "pause", "id" => id})
      #=> {:ok, "Stream cpu paused."} | {:error, "Not allowed: ..."}
  """

  use Phoenix.Component

  @actions %{
    {"device", "quarantine"} => %{action: :quarantine, label: "Quarantine", done: "quarantined"},
    {"device", "unquarantine"} => %{
      action: :unquarantine,
      label: "Unquarantine",
      done: "back in operation"
    },
    {"device", "retire"} => %{
      action: :retire,
      label: "Retire",
      done: "retired",
      confirm:
        "The device's certificates are revoked and it can no longer connect. " <>
          "A retired device cannot be brought back."
    },
    {"certificate", "revoke"} => %{
      action: :revoke,
      label: "Revoke",
      done: "revoked",
      confirm:
        "Whatever presents this certificate is refused from now on. " <>
          "A revoked certificate cannot be reinstated."
    },
    {"stream", "pause"} => %{action: :pause, label: "Pause", done: "paused"},
    {"stream", "resume"} => %{action: :resume, label: "Resume", done: "resumed"}
  }

  @kinds %{"device" => "Device", "certificate" => "Certificate", "stream" => "Stream"}

  @typedoc "An action waiting for confirmation (the `:pending_action` assign)."
  @type pending :: %{
          kind: String.t(),
          action: String.t(),
          id: String.t(),
          name: String.t() | nil,
          label: String.t(),
          warning: String.t(),
          reasons: [atom()]
        }

  @doc "The accepted `{kind, action}` pairs."
  @spec supported() :: [{String.t(), String.t()}]
  def supported, do: @actions |> Map.keys() |> Enum.sort()

  @doc "Whether the pair is asked about before it runs."
  @spec confirm?(String.t(), String.t()) :: boolean()
  def confirm?(kind, action) do
    match?(%{confirm: _}, Map.get(@actions, {kind, action}))
  end

  @doc "The revocation reasons the certificate resource's `:revoke` action accepts."
  @spec revocation_reasons() :: [atom()]
  def revocation_reasons do
    with %{arguments: arguments} <- Ash.Resource.Info.action(AshPki.certificate(), :revoke),
         %{constraints: constraints} <- Enum.find(arguments, &(&1.name == :reason)),
         [_ | _] = reasons <- Keyword.get(constraints, :one_of) do
      reasons
    else
      _ -> []
    end
  end

  # ─── running ───────────────────────────────────────────────────────────

  @doc """
  Run one of the supported actions as `actor`. `params` carries
  `"kind"`, `"action"`, `"id"` and, for `revoke`, optionally `"reason"`.

  Returns `{:ok, message}` or `{:error, message}`; the message is meant
  for the person who clicked.
  """
  @spec run(term(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def run(actor, params) when is_map(params) do
    case normalise(params) do
      %{"kind" => kind, "action" => action, "id" => id} = params
      when is_binary(kind) and is_binary(action) and is_binary(id) ->
        run(actor, kind, action, id, params)

      _ ->
        {:error, "Unknown action."}
    end
  end

  def run(_actor, _params), do: {:error, "Unknown action."}

  # The confirmation form posts the id as `_id` (an input named `id`
  # would shadow the form's own id).
  defp normalise(%{"_id" => id} = params), do: params |> Map.delete("_id") |> Map.put("id", id)
  defp normalise(params), do: params

  defp run(actor, kind, action, id, params) do
    with {:ok, spec} <- fetch_spec(kind, action),
         {:ok, input} <- input(kind, action, params),
         {:ok, record} <- fetch_record(kind, id, actor),
         {:ok, updated} <- update(record, spec.action, input, actor) do
      {:ok, "#{Map.fetch!(@kinds, kind)} #{name_of(kind, updated)} #{spec.done}#{suffix(input)}."}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      {:error, error} -> {:error, explain(error, kind, action)}
    end
  end

  defp fetch_spec(kind, action) do
    case Map.fetch(@actions, {kind, action}) do
      {:ok, spec} -> {:ok, spec}
      :error -> {:error, "Unknown action."}
    end
  end

  defp input("certificate", "revoke", params) do
    case Map.get(params, "reason") do
      reason when reason in [nil, ""] ->
        {:ok, %{}}

      reason ->
        case Enum.find(revocation_reasons(), &(Atom.to_string(&1) == reason)) do
          nil -> {:error, "Unknown revocation reason."}
          atom -> {:ok, %{reason: atom}}
        end
    end
  end

  defp input(_kind, _action, _params), do: {:ok, %{}}

  defp suffix(%{reason: reason}), do: " (#{reason})"
  defp suffix(_input), do: ""

  defp resource("device"), do: SootCore.device()
  defp resource("certificate"), do: AshPki.certificate()
  defp resource("stream"), do: SootTelemetry.stream_row()

  defp fetch_record(kind, id, actor) do
    if SootAdmin.Devices.uuid?(id) do
      case Ash.get(resource(kind), id, actor: actor, not_found_error?: false) do
        {:ok, nil} -> {:error, not_found(kind)}
        {:ok, record} -> {:ok, record}
        {:error, %Ash.Error.Forbidden{} = error} -> {:error, error}
        {:error, _} -> {:error, not_found(kind)}
      end
    else
      {:error, not_found(kind)}
    end
  end

  defp not_found(kind),
    do: "#{Map.fetch!(@kinds, kind)} not found, or not visible to your user."

  defp update(record, action, input, actor) do
    record
    |> Ash.Changeset.for_update(action, input, actor: actor)
    |> Ash.update()
  end

  defp name_of("device", record), do: Map.get(record, :serial) || record.id
  defp name_of("certificate", record), do: Map.get(record, :subject_dn) || record.id
  defp name_of("stream", record), do: to_string(Map.get(record, :name) || record.id)

  defp explain(%Ash.Error.Forbidden{}, kind, action),
    do: "Not allowed: your user may not #{action} this #{kind}."

  defp explain(%{errors: [_ | _] = errors}, kind, action) do
    "Could not #{action} the #{kind}: " <> Enum.map_join(errors, "; ", &error_text/1)
  end

  defp explain(error, kind, action), do: "Could not #{action} the #{kind}: " <> error_text(error)

  defp error_text(%AshStateMachine.Errors.NoMatchingTransition{old_state: from, target: to}),
    do: "it is #{from}, and cannot go from there to #{to}"

  defp error_text(%{__exception__: true} = error), do: Exception.message(error)
  defp error_text(other), do: inspect(other)

  # ─── LiveView side ─────────────────────────────────────────────────────

  @doc "Set the `:pending_action` assign `confirmation/1` reads. Call it in `mount/3`."
  @spec init(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def init(socket), do: assign(socket, :pending_action, nil)

  @doc """
  Handle the `soot_admin:ask`, `soot_admin:cancel` and `soot_admin:run`
  events of `button/1` and `confirmation/1`.

  Options: `:actor` (required), the user the action runs as.

  `soot_admin:run` puts an `:info` flash on success and an `:error`
  flash otherwise, and clears the pending confirmation. An action that
  needs confirming only runs from the confirmation; sent on its own it
  is turned into the question.
  """
  @spec handle_event(Phoenix.LiveView.Socket.t(), String.t(), map(), keyword()) ::
          Phoenix.LiveView.Socket.t()
  def handle_event(socket, event, params, opts)

  def handle_event(socket, "soot_admin:ask", params, _opts) do
    assign(socket, :pending_action, pending(normalise(params)))
  end

  def handle_event(socket, "soot_admin:cancel", _params, _opts) do
    assign(socket, :pending_action, nil)
  end

  def handle_event(socket, "soot_admin:run", params, opts) do
    actor = Keyword.fetch!(opts, :actor)
    params = normalise(params)
    kind = Map.get(params, "kind")
    action = Map.get(params, "action")

    if confirm?(kind, action) and not confirmed?(socket, params) do
      assign(socket, :pending_action, pending(params))
    else
      {level, message} =
        case run(actor, params) do
          {:ok, message} -> {:info, message}
          {:error, message} -> {:error, message}
        end

      socket
      |> assign(:pending_action, nil)
      |> Phoenix.LiveView.clear_flash()
      |> Phoenix.LiveView.put_flash(level, message)
    end
  end

  def handle_event(socket, _event, _params, _opts), do: socket

  # Confirmed means: this is the action the page is currently asking about.
  defp confirmed?(socket, params) do
    case socket.assigns[:pending_action] do
      %{kind: kind, action: action, id: id} ->
        {kind, action, id} == {params["kind"], params["action"], params["id"]}

      _ ->
        false
    end
  end

  defp pending(%{"kind" => kind, "action" => action, "id" => id} = params)
       when is_binary(id) do
    case Map.get(@actions, {kind, action}) do
      %{confirm: warning, label: label} ->
        %{
          kind: kind,
          action: action,
          id: id,
          name: Map.get(params, "name"),
          label: label,
          warning: warning,
          reasons: if(action == "revoke", do: revocation_reasons(), else: [])
        }

      _ ->
        nil
    end
  end

  defp pending(_params), do: nil

  # ─── components ────────────────────────────────────────────────────────

  attr :kind, :string, required: true, values: ~w(device certificate stream)
  attr :action, :string, required: true
  attr :id, :string, required: true, doc: "The record's id."
  attr :name, :string, default: nil, doc: "What to call the record in the confirmation."
  attr :label, :string, default: nil
  attr :class, :string, default: "border rounded px-2 py-1 text-sm"

  @doc """
  A button that runs (or, for `retire` and `revoke`, asks about) one of
  the supported actions on the record `id`.
  """
  def button(assigns) do
    spec =
      Map.get(@actions, {assigns.kind, assigns.action}) ||
        raise ArgumentError,
              "unsupported action #{inspect({assigns.kind, assigns.action})}; " <>
                "supported: #{inspect(supported())}"

    assigns =
      assigns
      |> assign(:event, if(spec[:confirm], do: "soot_admin:ask", else: "soot_admin:run"))
      |> assign(:text, assigns.label || spec.label)

    ~H"""
    <button
      type="button"
      id={"soot-action-#{@kind}-#{@action}-#{@id}"}
      class={@class}
      phx-click={@event}
      phx-value-kind={@kind}
      phx-value-action={@action}
      phx-value-id={@id}
      phx-value-name={@name}
    >
      {@text}
    </button>
    """
  end

  attr :pending, :any, required: true, doc: "The `:pending_action` assign."
  attr :id, :string, default: "soot-action-confirm"

  @doc """
  The confirm step of `retire` and `revoke`: what is about to happen,
  a Confirm and a Cancel button, and for `revoke` the reason to record.
  Renders nothing while no action is pending.
  """
  def confirmation(assigns) do
    ~H"""
    <form
      :if={@pending}
      id={@id}
      phx-submit="soot_admin:run"
      role="alertdialog"
      class="border border-red-600 rounded p-4 mb-4"
    >
      <input type="hidden" name="kind" value={@pending.kind} />
      <input type="hidden" name="action" value={@pending.action} />
      <input type="hidden" name="_id" value={@pending.id} />
      <p class="font-bold">
        {@pending.label} {@pending.kind} {@pending.name || @pending.id}?
      </p>
      <p class="mb-2">{@pending.warning}</p>
      <label :if={@pending.reasons != []} class="block mb-2">
        Reason
        <select name="reason" id={"#{@id}-reason"}>
          <option :for={reason <- @pending.reasons} value={reason}>{reason}</option>
        </select>
      </label>
      <button type="submit" id={"#{@id}-yes"} class="border rounded px-2 py-1 text-sm font-bold">
        {@pending.label}
      </button>
      <button
        type="button"
        id={"#{@id}-no"}
        class="border rounded px-2 py-1 text-sm"
        phx-click="soot_admin:cancel"
      >
        Cancel
      </button>
    </form>
    """
  end

  attr :flash, :map, required: true
  attr :id, :string, default: "soot-flash"

  @doc """
  The `:info` and `:error` flash messages, for pages whose layout does
  not render flash itself.
  """
  def flash(assigns) do
    ~H"""
    <div id={@id}>
      <p
        :if={message = Phoenix.Flash.get(@flash, :info)}
        id={"#{@id}-info"}
        role="status"
        class="border border-green-700 text-green-900 rounded p-2 mb-4"
      >
        {message}
      </p>
      <p
        :if={message = Phoenix.Flash.get(@flash, :error)}
        id={"#{@id}-error"}
        role="alert"
        class="border border-red-700 text-red-900 rounded p-2 mb-4"
      >
        {message}
      </p>
    </div>
    """
  end
end
