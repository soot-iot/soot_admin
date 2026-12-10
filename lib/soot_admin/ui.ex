defmodule SootAdmin.UI do
  @moduledoc """
  The shared pieces every admin page is built from, and the one place
  their markup is decided:

    * `toolbar/1` — the row above a page's content: title, controls;
    * `panel/1` — a bordered block with a heading row;
    * `data_table/1` — the table shell (sticky header, own scrollbars);
    * `kv/1` — a key/value block;
    * `status/1` — a status badge (a coloured dot and the word);
    * `id/1` — an id, serial or fingerprint: cut short, whole on hover
      and selected by one click so it can be copied;
    * `time/1` — a UTC timestamp, optionally with its age;
    * `expiry/1` — a certificate's expiry, flagged when it is near;
    * `note/1`, `empty/1` — a message and an empty state.

  They emit only `soot-*` class names. What those look like is in
  `priv/soot_admin.css`, which the host app imports and can override;
  nothing here depends on Tailwind or a component library.

  The colour of a status comes from `status_kind/1`:

  | kind    | statuses                                              |
  |---------|-------------------------------------------------------|
  | `:ok`   | `operational`, `active`                               |
  | `:warn` | `quarantined`, `paused`, `expiring`                   |
  | `:bad`  | `revoked`, `error`                                    |
  | `:off`  | `retired`, `expired`, `superseded`                    |
  | `:none` | everything else (`bootstrapped`, `unprovisioned`, …)  |
  """

  use Phoenix.Component

  alias SootAdmin.Format

  # ─── layout ────────────────────────────────────────────────────────────

  attr :title, :string, default: nil
  attr :id, :string, default: nil
  slot :inner_block
  slot :actions, doc: "Controls pushed to the right-hand end."

  @doc "The row above a page's content."
  def toolbar(assigns) do
    ~H"""
    <div id={@id} class="soot-toolbar">
      <h2 :if={@title} class="soot-title">{@title}</h2>
      {render_slot(@inner_block)}
      <div :if={@actions != []} class="soot-toolbar-end">{render_slot(@actions)}</div>
    </div>
    """
  end

  attr :title, :string, default: nil
  attr :id, :string, default: nil
  attr :flush, :boolean, default: false, doc: "No padding around the body (for a table)."
  attr :wide, :boolean, default: false, doc: "Two columns wide in a `soot-grid`."
  slot :head, doc: "Shown in the heading row, after the title."
  slot :inner_block, required: true

  @doc "A bordered block with a heading row."
  def panel(assigns) do
    ~H"""
    <section id={@id} class={["soot-panel", @wide && "soot-panel-wide"]}>
      <div :if={@title || @head != []} class="soot-panel-head">
        <h3 :if={@title} class="soot-heading">{@title}</h3>
        {render_slot(@head)}
      </div>
      <div :if={!@flush} class="soot-panel-body">{render_slot(@inner_block)}</div>
      {if @flush, do: render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, default: nil
  attr :rows, :list, required: true
  attr :row_id, :any, default: nil, doc: "A function giving a row's DOM id."

  slot :col, required: true do
    attr :label, :string
    attr :class, :string, doc: "`soot-num` right-aligns the column."
  end

  @doc """
  The table shell: compact rows, a header that stays in view, and
  scrollbars of its own, so a wide table scrolls inside its box.
  """
  def data_table(assigns) do
    ~H"""
    <div class="soot-table-wrap">
      <table id={@id} class="soot-table">
        <thead>
          <tr>
            <th :for={col <- @col} class={col[:class]}>{col[:label]}</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} id={@row_id && @row_id.(row)}>
            <td :for={col <- @col} class={col[:class]}>{render_slot(col, row)}</td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :id, :string, default: nil

  slot :item, required: true do
    attr :label, :string, required: true
    attr :id, :string
  end

  @doc "A key/value block."
  def kv(assigns) do
    ~H"""
    <dl id={@id} class="soot-kv">
      <%= for item <- @item do %>
        <dt>{item.label}</dt>
        <dd id={item[:id]}>{render_slot(item)}</dd>
      <% end %>
    </dl>
    """
  end

  # ─── values ────────────────────────────────────────────────────────────

  attr :value, :any, required: true, doc: "A status atom or string; `nil` renders nothing."
  attr :id, :string, default: nil
  attr :kind, :atom, default: nil, doc: "Override `status_kind/1`."

  @doc "A status badge: a dot in the status colour and the status in words."
  def status(%{value: nil} = assigns), do: ~H""

  def status(assigns) do
    assigns = assign(assigns, :kind, assigns.kind || status_kind(assigns.value))

    ~H"""
    <span id={@id} class={["soot-badge", "soot-badge-#{@kind}"]}>{@value}</span>
    """
  end

  @doc "What a status means for its colour. See the module documentation."
  @spec status_kind(term()) :: :ok | :warn | :bad | :off | :none
  def status_kind(value) do
    case to_string(value) do
      v when v in ~w(operational active) -> :ok
      v when v in ~w(quarantined paused expiring) -> :warn
      v when v in ~w(revoked error) -> :bad
      v when v in ~w(retired expired superseded) -> :off
      _ -> :none
    end
  end

  attr :value, :any, required: true
  attr :id, :string, default: nil
  attr :width, :atom, default: :short, values: [:short, :wide, :full]

  @doc """
  An id, serial number or fingerprint in monospace. `:short` shows
  about eight characters, `:wide` thirteen, `:full` all of it. The whole
  value is the element's title and its text, so one click selects it.
  """
  def id(%{value: nil} = assigns), do: ~H(<span class="soot-muted">—</span>)

  def id(assigns) do
    ~H"""
    <span id={@id} class={["soot-id", @width != :short && "soot-id-#{@width}"]} title={@value}>{@value}</span>
    """
  end

  attr :value, :any, required: true, doc: "`DateTime`, `NaiveDateTime` or `nil`."
  attr :id, :string, default: nil
  attr :now, :any, default: nil, doc: "When given, the age relative to it follows the time."

  attr :brief, :boolean,
    default: false,
    doc: "With `now`: only the age, for a narrow column; the time is the title."

  @doc """
  A timestamp as `2026-04-27 12:30:05` in UTC (the page says so once),
  with the full value as its title. `brief` shows only how long ago it
  was (`2m ago`) and leaves the time to the title.
  """
  def time(%{value: nil} = assigns), do: ~H(<span class="soot-muted">—</span>)

  def time(%{brief: true, now: %DateTime{}} = assigns) do
    ~H"""
    <time id={@id} datetime={Format.value(@value)} title={Format.time(@value) <> " UTC"}>
      {Format.age(@value, @now)}
    </time>
    """
  end

  def time(assigns) do
    ~H"""
    <time id={@id} datetime={Format.value(@value)} title={Format.value(@value) <> " UTC"}>
      {Format.time(@value)}
      <span :if={@now} class="soot-muted">{Format.age(@value, @now)}</span>
    </time>
    """
  end

  attr :value, :any, required: true, doc: "When a certificate stops being valid."
  attr :now, :any, required: true
  attr :within_days, :integer, default: 30
  attr :active, :boolean, default: true, doc: "`false` for a certificate that is revoked."

  @doc """
  A certificate's expiry: the time, how far off it is, and an
  `expiring` badge within `within_days` of it (`expired` after it) for
  a certificate that is still active.
  """
  def expiry(%{value: nil} = assigns), do: ~H(<span class="soot-muted">—</span>)

  def expiry(assigns) do
    assigns = assign(assigns, :days, DateTime.diff(assigns.value, assigns.now, :day))

    ~H"""
    <.time value={@value} now={@now} />
    <.status :if={@active and @days < 0} value="expired" />
    <.status :if={@active and @days >= 0 and @days < @within_days} value="expiring" />
    """
  end

  attr :kind, :atom, default: :none, values: [:none, :ok, :warn, :bad]
  attr :id, :string, default: nil
  attr :role, :string, default: nil
  slot :inner_block, required: true

  @doc "A message: an outcome, a warning, an error."
  def note(assigns) do
    ~H"""
    <p id={@id} role={@role} class={["soot-note", @kind != :none && "soot-note-#{@kind}"]}>
      {render_slot(@inner_block)}
    </p>
    """
  end

  attr :id, :string, default: nil
  slot :inner_block, required: true

  @doc "An empty state."
  def empty(assigns) do
    ~H"""
    <p id={@id} class="soot-empty">{render_slot(@inner_block)}</p>
    """
  end
end
