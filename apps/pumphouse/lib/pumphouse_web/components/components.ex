defmodule PumphouseWeb.Components do
  @moduledoc "The parts that pages share. Text from outside the app is only ever shown through `untrusted` and `markdown`."
  use Phoenix.Component
  alias Pumphouse.Changes.{Aids, Change, Gates}
  alias Pumphouse.Content.{Markdown, Text}
  alias Pumphouse.Runs.Instruction

  attr :flash, :map, required: true
  attr :actor, :map, required: true

  attr :connected, :boolean,
    required: true,
    doc: "Controls stay disabled until this is true, because a click before then would be lost"

  attr :crumbs, :list, default: [], doc: "Pairs of a label and a path"
  attr :wide, :boolean, default: false
  slot :inner_block, required: true

  def page(assigns) do
    ~H"""
    <a class="skip" href="#content">Skip to content</a>
    <header class="top">
      <nav aria-label="Breadcrumb">
        <a class="brand" href="/projects"><.mark />Pumphouse</a>
        <span :for={{label, path} <- @crumbs} class="crumb"><.link navigate={path}>{label}</.link></span>
      </nav>
      <div class="who">
        <a :if={@actor.role in [:owner, :developer]} href="/approvals">Inbox</a>
        <a :if={@actor.role == :owner} href="/invitations">Invitations</a>
        <a href="https://www.pumphouse.dev" rel="noopener noreferrer" target="_blank">Website</a>
        <span :if={@actor.person}>{@actor.person.username}</span>
        <span class="muted">{role_name(@actor.role)}</span>
        <a :if={!@actor.person} href="/session">Sign in</a>
        <form action="/api/session" method="post">
          <input type="hidden" name="_method" value="delete" />
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <button class="quiet" type="submit">{if @actor.person, do: "Sign out", else: "End session"}</button>
        </form>
      </div>
    </header>
    <div class="flash" role="alert" aria-live="assertive">
      <p :if={message = Phoenix.Flash.get(@flash, :error)} class="error">
        <.icon name="fail" /> {message}
      </p>
      <p :if={message = Phoenix.Flash.get(@flash, :info)}><.icon name="pass" /> {message}</p>
    </div>
    <main id="content" class={@wide && "wide"}>
      <fieldset class="controls" disabled={not @connected}>{render_slot(@inner_block)}</fieldset>
    </main>
    """
  end

  defp role_name(:owner), do: "Owner"
  defp role_name(:developer), do: "Developer"
  defp role_name(:viewer), do: "Viewer"

  @doc "The logo, drawn like the favicon but without its background."
  def mark(assigns) do
    ~H"""
    <svg class="mark" viewBox="3 1 26 29" aria-hidden="true">
      <path d="M10.5 13v14M5.5 27h10" />
      <circle cx="18" cy="12.5" r="7.5" />
      <circle class="hub" cx="18" cy="12.5" r="1.9" />
    </svg>
    """
  end

  attr :name, :string, required: true

  def icon(assigns) do
    ~H"""
    <svg
      class={"icon #{@name}"}
      viewBox="0 0 16 16"
      aria-hidden="true"
      fill="none"
      stroke="currentColor"
      stroke-width="1.75"
      stroke-linecap="round"
      stroke-linejoin="round"
    >
      <path :if={@name == "pass"} d="M3 8.5l3.2 3.2L13 5" />
      <path :if={@name == "fail"} d="M8 1.8l6.6 11.7H1.4zM8 6.3v3.2M8 11.6v.1" />
      <path :if={@name == "wait"} d="M8 4.2V8l2.4 1.6M8 1.8a6.2 6.2 0 100 12.4A6.2 6.2 0 008 1.8z" />
      <path :if={@name == "live"} d="M8 5.5a2.5 2.5 0 100 5 2.5 2.5 0 000-5z" />
    </svg>
    """
  end

  attr :tone, :atom, values: [:muted, :good, :action, :busy, :bad], required: true
  slot :inner_block, required: true

  def badge(assigns) do
    ~H"""
    <span class={"badge #{@tone}"}><.icon name={badge_icon(@tone)} />{render_slot(@inner_block)}</span>
    """
  end

  defp badge_icon(:muted), do: "pass"
  defp badge_icon(:good), do: "pass"
  defp badge_icon(:action), do: "live"
  defp badge_icon(:busy), do: "wait"
  defp badge_icon(:bad), do: "fail"

  attr :state, :atom, required: true

  def run_badge(assigns) do
    ~H"""
    <.badge tone={run_tone(@state)}>{run_name(@state)}</.badge>
    """
  end

  defp run_tone(state) when state in [:queued, :starting, :running], do: :busy
  defp run_tone(:finished), do: :good
  defp run_tone(:stopped), do: :muted
  defp run_tone(state) when state in [:interrupted, :over_budget, :failed], do: :bad

  defp run_name(:queued), do: "Queued"
  defp run_name(:starting), do: "Starting"
  defp run_name(:running), do: "Running"
  defp run_name(:finished), do: "Finished"
  defp run_name(:stopped), do: "Stopped"
  defp run_name(:interrupted), do: "Interrupted"
  defp run_name(:over_budget), do: "Limit reached"
  defp run_name(:failed), do: "Failed"

  attr :state, :atom, required: true

  def project_badge(assigns) do
    ~H"""
    <.badge :if={@state == :creating} tone={:busy}>Creating</.badge>
    <.badge :if={@state == :active} tone={:good}>Ready</.badge>
    <.badge :if={@state == :deleting} tone={:busy}>Being deleted</.badge>
    """
  end

  attr :preview, :any, required: true

  def preview_badge(assigns) do
    ~H"""
    <.badge :if={@preview.asleep} tone={:muted}>Preview asleep</.badge>
    <.badge :if={@preview.state == :pending and not @preview.asleep} tone={:busy}>
      Preview deploying
    </.badge>
    <.badge :if={@preview.state == :healthy and not @preview.asleep} tone={:good}>
      Preview live
    </.badge>
    <.badge :if={@preview.state == :failed and not @preview.asleep} tone={:bad}>
      Preview failed
    </.badge>
    <.badge :if={@preview.state in [:removing, :removed]} tone={:muted}>Preview removed</.badge>
    """
  end

  attr :release, :map, required: true

  def release_badge(assigns) do
    ~H"""
    <.badge :if={@release.state == :building} tone={:busy}>
      {if @release.digest, do: "Being deployed to staging", else: "Building"}
    </.badge>
    <.badge :if={@release.state == :waiting} tone={:action}>Waiting</.badge>
    <.badge :if={@release.state == :live} tone={:good}>Live</.badge>
    <.badge :if={@release.state == :retired} tone={:muted}>Retired</.badge>
    <.badge :if={@release.state == :failed} tone={:bad}>Failed</.badge>
    """
  end

  attr :site, :any, required: true, doc: "A staging or production environment, or nil"

  def site_badge(assigns) do
    ~H"""
    <.badge :if={@site == nil or @site.digest == nil} tone={:muted}>Not deployed</.badge>
    <%= if @site && @site.digest do %>
      <.badge :if={@site.asleep} tone={:muted}>Asleep</.badge>
      <.badge :if={@site.state == :pending and not @site.asleep} tone={:busy}>
        {if @site.deployment.state == :running, do: "Being deployed", else: "Starting"}
      </.badge>
      <.badge :if={@site.state == :healthy and not @site.asleep} tone={:good}>Healthy</.badge>
      <.badge :if={@site.state == :failed and not @site.asleep} tone={:bad}>Not healthy</.badge>
    <% end %>
    """
  end

  attr :can_act, :boolean, required: true
  attr :button, :string, required: true

  @doc "Says that a site sleeps, and lets a developer wake it."
  def asleep(assigns) do
    ~H"""
    <section class="panel">
      <p>
        This site has no running pods. A site sleeps 24 hours after it was last deployed or woken, and visits do not wake it.
      </p>
      <button :if={@can_act} class="button primary" phx-click="wake" phx-disable-with="Waking">{@button}</button>
      <p :if={not @can_act} class="muted">A developer can wake it here.</p>
    </section>
    """
  end

  def environment_name(:staging), do: "Staging"
  def environment_name(:production), do: "Production"

  attr :changes, :list, required: true
  attr :project, :map, required: true

  @doc "The changes in a release, with links. Their titles come from people."
  def release_changes(assigns) do
    ~H"""
    <ul class="rows">
      <li :for={change <- @changes}>
        <.link navigate={"/projects/#{@project.name}/changes/#{Change.label(change)}"}>
          <code>{Change.label(change)}</code>
          <span class="grow"><.untrusted text={change.title} /></span>
        </.link>
      </li>
    </ul>
    """
  end

  attr :deployments, :list, required: true
  attr :project, :map, required: true

  def deployments(assigns) do
    ~H"""
    <p :if={@deployments == []} class="muted">There are no deployments yet.</p>
    <ul :if={@deployments != []} class="rows history">
      <li :for={deployment <- @deployments}>
        <.time at={deployment.inserted_at} />
        <span class="grow">
          <.link
            :if={Ecto.assoc_loaded?(deployment.release)}
            navigate={"/projects/#{@project.name}/releases/#{deployment.release.number}"}
          >Release {deployment.release.number}</.link>
          <span :if={not Ecto.assoc_loaded?(deployment.release)}>
            {environment_name(deployment.kind)}
          </span>
          <span class="muted">{deployment_cause(deployment)}</span>
          <span :if={deployment.change_list not in [nil, ""]} class="detail">{"Changes: #{deployment.change_list}"}</span>
          <details :if={deployment.error}>
            <summary>Error</summary>
            <pre class="error"><.untrusted text={deployment.error} terminal /></pre>
          </details>
        </span>
        <.badge :if={deployment.state == :running} tone={:busy}>In progress</.badge>
        <.badge :if={deployment.state == :healthy} tone={:good}>Healthy</.badge>
        <.badge :if={deployment.state == :failed} tone={:bad}>Failed</.badge>
      </li>
    </ul>
    """
  end

  defp deployment_cause(%{cause: :automatic}), do: "Started by Pumphouse"
  defp deployment_cause(%{cause: :retry, person: person}), do: "Tried again by #{person.username}"
  defp deployment_cause(%{cause: :approval, person: person}), do: "Approved by #{person.username}"
  defp deployment_cause(%{cause: :rollback, person: person}), do: "Rollback by #{person.username}"

  attr :result, :any, required: true

  def ci_badge(assigns) do
    ~H"""
    <.badge :if={@result.state == :running} tone={:busy}>CI running</.badge>
    <.badge :if={@result.state == :passed} tone={:good}>CI passed</.badge>
    <.badge :if={@result.state in [:failed, :unreported]} tone={:bad}>CI failed</.badge>
    """
  end

  attr :failure, :map, required: true
  attr :change, :map, required: true
  attr :can_act, :boolean, required: true

  @doc "What failed for a change's latest commit. Nothing happens to it until someone decides."
  def failure(assigns) do
    ~H"""
    <div class="failure">
      <p class="error"><.icon name="fail" /> {failure_name(@failure.kind)}</p>
      <div :if={@can_act} class="actions">
        <button
          class="button primary"
          phx-click="send_failure"
          phx-value-id={@change.id}
          phx-value-commit={@failure.commit}
          phx-disable-with="Sending"
        >Send to agent</button>
        <button
          class="button"
          phx-click="rerun"
          phx-value-id={@change.id}
          phx-disable-with="Starting"
        >Run CI again</button>
      </div>
      <details open>
        <summary>Error</summary>
        <pre><.untrusted text={@failure.error} terminal /></pre>
      </details>
    </div>
    """
  end

  defp failure_name(:ci), do: "CI failed for the latest commit"
  defp failure_name(:preview), do: "The preview of the latest commit failed"

  attr :change, :map, required: true

  @doc "A change's five gates in order. Only a gate that waits for a person is bright."
  def gates(assigns) do
    assigns =
      assign(
        assigns,
        :gates,
        for(name <- Gates.names(), do: shown(assigns.change, name))
      )

    ~H"""
    <ol class="gates" aria-label="Gates">
      <li :for={gate <- @gates} class={gate.state}>
        <span class="valve" aria-hidden="true"></span>
        <.link navigate={gate_path(@change, gate.name)}>{gate_name(gate.name)}</.link>
        <small>{gate_state(gate.state)}</small>
      </li>
    </ol>
    """
  end

  # Nobody can decide on a gate once the change is no longer open.
  defp shown(%Change{gates: gates, state: state}, name) do
    case Enum.find(gates, &(&1.name == name)) do
      %{state: :waiting} = gate when state != :open -> %{gate | state: :closed}
      gate -> gate
    end
  end

  @doc "The page where people decide on a gate. The change's project must be loaded."
  def gate_path(%Change{project: %{name: name}} = change, gate) do
    path = "/projects/#{name}/changes/#{Change.label(change)}"

    case gate do
      :test -> path <> "/preview"
      :pull_request -> path <> "#pull-request"
      stage when stage in [:intent, :spec, :build] -> "#{path}/#{stage}"
    end
  end

  def review_label(:test), do: "Try the preview"
  def review_label(gate), do: "Review the #{String.downcase(gate_name(gate))}"

  attr :commit, :string, required: true
  attr :label, :string, required: true

  @doc "Approves or rejects a gate for the commit that this page shows."
  def decide(assigns) do
    ~H"""
    <section class="panel decide" aria-label="Decision">
      <button
        class="button primary"
        phx-click="approve"
        phx-value-commit={@commit}
        phx-disable-with="Approving"
      >{@label}</button>
      <form id="reject" phx-submit="reject" class="write">
        <input type="hidden" name="commit" value={@commit} />
        <label for="reject-text">Or say what should change</label>
        <textarea id="reject-text" name="text" rows="3" maxlength="20000" required></textarea>
        <button class="button" type="submit" phx-disable-with="Sending">Reject and send to the agent</button>
      </form>
      <.public_notice />
    </section>
    """
  end

  attr :checks, :list, required: true, doc: "What Pumphouse.Changes.Checks says is missing"

  def missing(assigns) do
    ~H"""
    <p :if={@checks != []} class="muted">
      <.icon name="wait" />
      The latest commit still needs {Enum.map_join(@checks, ", ", &check_name/1)}.
    </p>
    """
  end

  defp check_name(:pull), do: "an open pull request"
  defp check_name(:ci), do: "CI to pass"
  defp check_name(:preview), do: "a working preview"
  defp check_name(:review), do: "a completed review"
  defp check_name(:fix_pass), do: "the fixes for the first review"

  attr :change, :map, required: true

  @doc "Whether a change is on its way into main or closed. An open change that is not approved shows nothing."
  def change_state(assigns) do
    assigns =
      assign(assigns, approved?: Enum.all?(assigns.change.gates, &(&1.state == :approved)))

    ~H"""
    <p :if={@change.state == :open and @approved?} role="status">
      <.badge tone={:busy}>Waiting to merge</.badge>
    </p>
    <p :if={@change.state == :merging} role="status">
      <.badge tone={:busy}>Being merged</.badge>
    </p>
    <p :if={@change.state == :merged}>
      <.badge tone={:good}>Merged</.badge>
      Commit <code>{String.slice(@change.merged_commit, 0, 7)}</code> on main
    </p>
    <p :if={@change.merge_error} class="error">
      <.icon name="fail" /> The last attempt to merge failed. Pumphouse keeps trying.
      GitHub said: <.untrusted text={@change.merge_error} />
    </p>
    <p :if={@change.state == :closing} role="status">
      <.badge tone={:busy}>Being closed</.badge>
    </p>
    <p :if={@change.state == :closed}>
      <.badge tone={:muted}>Closed</.badge>
    </p>
    <p :if={@change.close_error} class="error">
      <.icon name="fail" /> The last attempt to close this change failed. Pumphouse keeps trying.
      <.untrusted text={@change.close_error} />
    </p>
    """
  end

  attr :findings, :list, required: true

  @doc "What a review found, most severe first. The text comes from an agent."
  def findings(assigns) do
    ~H"""
    <p :if={@findings == []} class="muted">The review found nothing.</p>
    <ol :if={@findings != []} class="findings">
      <li :for={finding <- @findings} class={finding.severity}>
        <p>
          <strong class="severity">{severity_name(finding.severity)}</strong>
          <.untrusted text={finding.summary} />
        </p>
        <code><.untrusted text={place(finding)} /></code>
        <p class="detail"><.untrusted text={finding.detail} /></p>
      </li>
    </ol>
    """
  end

  defp severity_name(:major), do: "Major"
  defp severity_name(:moderate), do: "Moderate"
  defp severity_name(:minor), do: "Minor"

  defp place(%{path: path, line: nil}), do: path
  defp place(%{path: path, line: line}), do: "#{path}:#{line}"

  def gate_name(:intent), do: "Intent"
  def gate_name(:spec), do: "Spec"
  def gate_name(:build), do: "Build"
  def gate_name(:test), do: "Test"
  def gate_name(:pull_request), do: "Pull request"
  defp gate_state(:closed), do: "Not ready"
  defp gate_state(:waiting), do: "Needs a decision"
  defp gate_state(:approved), do: "Approved"
  def stage_name(:code), do: "Code"
  def stage_name(:rebase), do: "Rebase"
  def stage_name(:conflicts), do: "Conflict fix"
  def stage_name(:review), do: "Review"
  def stage_name(stage), do: gate_name(stage)

  attr :collisions, :map,
    required: true,
    doc: "Change numbers, each with the paths that it shares"

  attr :project, :map, required: true

  def collisions(assigns) do
    ~H"""
    <section :if={@collisions != %{}} class="panel collisions" aria-label="Overlapping changes">
      <h2><.icon name="fail" /> Other open changes touch the same files</h2>
      <ul>
        <li :for={{number, paths} <- Enum.sort(@collisions)}>
          <.link navigate={"/projects/#{@project.name}/changes/#{Change.label(number)}"}>
            Change <code>{Change.label(number)}</code>
          </.link>
          <ul>
            <li :for={path <- Enum.take(paths, 20)}><code><.untrusted text={path} /></code></li>
            <li :if={length(paths) > 20} class="muted">and {length(paths) - 20} more</li>
          </ul>
        </li>
      </ul>
    </section>
    """
  end

  attr :changes, :list, required: true
  attr :statuses, :map, required: true, doc: "What Pumphouse.Changes.Status says about each"
  attr :collisions, :map, required: true
  attr :project, :map, required: true

  def change_list(assigns) do
    ~H"""
    <p :if={@changes == []} class="muted">There are no changes yet.</p>
    <ul :if={@changes != []} class="rows">
      <li :for={change <- @changes}>
        <.link navigate={"/projects/#{@project.name}/changes/#{Change.label(change)}"}>
          <code>{Change.label(change)}</code>
          <span class="grow"><.untrusted text={change.title} /></span>
        </.link>
        <.badge :if={change.state == :merging} tone={:busy}>Being merged</.badge>
        <.badge :if={change.state == :merged} tone={:good}>Merged</.badge>
        <.badge :if={change.state == :closing} tone={:busy}>Being closed</.badge>
        <.badge :if={change.state == :closed} tone={:muted}>Closed</.badge>
        <.status_badge :for={status <- Map.get(@statuses, change.number, [])} status={status} />
        <.badge :if={others = @collisions[change.number]} tone={:bad}>
          Overlaps {Enum.map_join(Enum.sort(Map.keys(others)), ", ", &Change.label/1)}
        </.badge>
        <.preview_badge :if={change.preview} preview={change.preview} />
      </li>
    </ul>
    """
  end

  attr :status, :any, required: true

  defp status_badge(%{status: {:run, run}} = assigns) do
    assigns = assign(assigns, :run, run)

    ~H"""
    <.badge tone={run_tone(@run.state)}>
      {stage_name(@run.stage)} {String.downcase(run_name(@run.state))}
    </.badge>
    """
  end

  defp status_badge(%{status: {:gate, gate}} = assigns) do
    assigns = assign(assigns, :gate, gate)

    ~H"""
    <.badge tone={:action}>{gate_name(@gate)} needs a decision</.badge>
    """
  end

  defp status_badge(%{status: {:failure, :ci}} = assigns) do
    ~H"""
    <.badge tone={:bad}>CI failed</.badge>
    """
  end

  # The preview has its own badge.
  defp status_badge(%{status: {:failure, :preview}} = assigns), do: ~H""

  defp status_badge(%{status: :pull_closed} = assigns) do
    ~H"""
    <.badge tone={:muted}>Pull request closed</.badge>
    """
  end

  defp status_badge(%{status: :approved} = assigns) do
    ~H"""
    <.badge tone={:busy}>Waiting to merge</.badge>
    """
  end

  defp status_badge(%{status: :checks} = assigns) do
    ~H"""
    <.badge tone={:busy}>Waiting for checks</.badge>
    """
  end

  defdelegate waiting_gate(change), to: Change

  @doc "Reminds people who can read what they write."
  def public_notice(assigns) do
    ~H"""
    <p class="notice muted">
      This is public. Anyone can read intents, specs, and builds on GitHub, and anyone can open previews and staging sites. Pumphouse viewers can see comments and run history.
    </p>
    """
  end

  attr :instructions, :list, required: true

  @doc "What people told the agent. One without a run waits for the next run that works on the change."
  def instructions(assigns) do
    ~H"""
    <ul class="rows history">
      <li :for={instruction <- @instructions}>
        <strong>{instruction.person.username}</strong>
        <span class="grow detail"><.untrusted text={instruction.text} /></span>
        <span class="muted">{instruction_state(instruction)}</span>
      </li>
    </ul>
    """
  end

  defp instruction_state(%Instruction{run_id: nil}), do: "Waiting for the next run"
  defp instruction_state(%Instruction{delivered_at: nil}), do: "Waiting"
  defp instruction_state(%Instruction{}), do: "Read by the agent"

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :placeholder, :string, default: nil
  attr :button, :string, required: true
  attr :event, :string, required: true
  attr :rows, :integer, default: 3

  def write_box(assigns) do
    ~H"""
    <form id={@id} phx-submit={@event} class="write">
      <label for={"#{@id}-text"}>{@label}</label>
      <textarea
        id={"#{@id}-text"}
        name="text"
        rows={@rows}
        maxlength="20000"
        placeholder={@placeholder}
        required
      ></textarea>
      <button class="button primary" type="submit" phx-disable-with="Sending">{@button}</button>
    </form>
    """
  end

  attr :text, :string, required: true
  attr :terminal, :boolean, default: false

  @doc "Untrusted plain text, with markers for characters that cannot be seen."
  def untrusted(assigns) do
    parts = if assigns.terminal, do: Text.terminal(assigns.text), else: Text.exact(assigns.text)
    # Spaces matter here, so this HTML is not written as a template, which could add some.
    assigns = assign(assigns, :html, {:safe, Text.html(parts)})
    ~H"{@html}"
  end

  attr :text, :string, required: true

  @doc "Warns that the `markdown` component hides some of a file's words. It goes above the controls that decide on the file."
  def hidden_words(assigns) do
    {_html, hides_words?} = Markdown.render(assigns.text)
    assigns = assign(assigns, hides_words?: hides_words?)

    ~H"""
    <p :if={@hides_words?} class="error">
      <.icon name="fail" />
      Some text in this file is not visible below. Read the source at the end of the page before you decide.
    </p>
    """
  end

  attr :text, :string, required: true

  @doc "Untrusted Markdown. If rendering it hides any words, its source is shown as well."
  def markdown(assigns) do
    {html, hides_words?} = Markdown.render(assigns.text)
    assigns = assign(assigns, html: html, hides_words?: hides_words?)

    ~H"""
    <article class="markdown">{@html}</article>
    <details open={@hides_words?} class="source">
      <summary>Source</summary>
      <pre><.untrusted text={@text} /></pre>
    </details>
    """
  end

  attr :change, :map, required: true

  @doc "Warns that the page cannot list every file. It goes above the controls that decide on the change."
  def files_incomplete(assigns) do
    ~H"""
    <p :if={@change.files_incomplete} class="error">
      <.icon name="fail" />
      This change is too large for GitHub to list all of its files. Look at the pull request on GitHub before you decide.
    </p>
    """
  end

  attr :change, :map, required: true

  @doc "The files that an approver should look at first."
  def aids(assigns) do
    assigns =
      assign(assigns,
        unplanned: Aids.unplanned(assigns.change),
        highlighted: Enum.filter(Aids.changed(assigns.change), &Aids.highlight(&1.path))
      )

    ~H"""
    <div :if={@unplanned != []} class="aid">
      <h3>Changed files that the plan does not list</h3>
      <ul>
        <li :for={file <- @unplanned}><code><.untrusted text={file.path} /></code></li>
      </ul>
    </div>
    <div :if={@highlighted != []} class="aid">
      <h3>Files that decide what is installed, built, or allowed</h3>
      <ul>
        <li :for={file <- @highlighted}>
          <code><.untrusted text={file.path} /></code>
          <span class="muted">{highlight_name(Aids.highlight(file.path))}</span>
        </li>
      </ul>
    </div>
    """
  end

  defp highlight_name(:dependency), do: "Dependencies"
  defp highlight_name(:configuration), do: "Configuration"

  attr :change, :map, required: true

  def diff(assigns) do
    assigns = assign(assigns, files: Aids.changed(assigns.change))

    ~H"""
    <details
      :for={file <- @files}
      class={["diff", Aids.highlight(file.path) && "highlighted"]}
      open={length(@files) <= 10 or Aids.highlight(file.path) != nil}
    >
      <summary>
        <code><.untrusted text={file.path} /></code>
        <span :if={kind = Aids.highlight(file.path)} class="flag">{highlight_name(kind)}</span>
        <span :if={Aids.unplanned?(@change, file)} class="muted">Not in the plan</span>
      </summary>
      <pre :if={file.patch}>{patch(file.patch)}</pre>
      <p :if={!file.patch} class="muted">
        GitHub does not show a diff for this file. It is binary, renamed, or too large.
      </p>
    </details>
    """
  end

  defp patch(patch) do
    lines =
      for line <- String.split(patch, "\n") do
        [~s(<span class="), line_class(line), ~s(">), Text.html(Text.exact(line)), "</span>\n"]
      end

    {:safe, lines}
  end

  defp line_class("+" <> _), do: "added"
  defp line_class("-" <> _), do: "removed"
  defp line_class("@@" <> _), do: "hunk"
  defp line_class(_line), do: "same"

  attr :at, :any, required: true

  def time(assigns) do
    ~H"""
    <time :if={@at} datetime={DateTime.to_iso8601(@at)}>{Calendar.strftime(@at, "%Y-%m-%d %H:%M")} UTC</time>
    """
  end

  def money(microdollars) when is_integer(microdollars),
    do: "$" <> Pumphouse.Projects.dollars(microdollars)
end
