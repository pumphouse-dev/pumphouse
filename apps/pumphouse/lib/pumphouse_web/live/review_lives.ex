defmodule PumphouseWeb.ReviewsLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Events, Reviews}
  alias PumphouseWeb.Load

  def mount(params, _session, socket) do
    Load.change(socket, params, fn socket, change ->
      if connected?(socket), do: Events.subscribe(Events.change(change.id))

      assign(socket,
        change: change,
        reviews: Reviews.list(change),
        page_title: "Reviews #{Change.label(change)}"
      )
    end)
  end

  def handle_info(:changed, socket),
    do: {:noreply, assign(socket, reviews: Reviews.list(socket.assigns.change))}

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={Load.crumbs(@change, [{"Reviews", "reviews"}])}
    >
      <h1>Reviews</h1>
      <p :if={@reviews == []} class="muted">
        A review starts when the change's pull request opens, and after every push to it.
      </p>
      <ul :if={@reviews != []} class="rows">
        <li :for={review <- @reviews}>
          <.link navigate={
            ~p"/projects/#{@change.project.name}/changes/#{Change.label(@change)}/reviews/#{review.id}"
          }>
            <span class="grow">Commit <code>{String.slice(review.commit, 0, 7)}</code></span>
          </.link>
          <span :if={review.completed_at} class="muted">{finding_count(review.findings)}</span>
          <.time at={review.inserted_at} />
          <.run_badge state={review.run.state} />
        </li>
      </ul>
    </.page>
    """
  end

  defp finding_count([]), do: "No findings"

  defp finding_count(findings) do
    counts = Enum.frequencies_by(findings, & &1.severity)

    for(severity <- [:major, :moderate, :minor], n = counts[severity], do: "#{n} #{severity}")
    |> Enum.join(", ")
  end
end

defmodule PumphouseWeb.ReviewLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Events, Reviews}
  alias PumphouseWeb.Load

  def mount(params, _session, socket) do
    Load.review(socket, params, fn socket, change, review ->
      if connected?(socket), do: Events.subscribe(Events.change(change.id))

      assign(socket,
        change: change,
        review: review,
        page_title: "Review #{Change.label(change)}"
      )
    end)
  end

  def handle_info(:changed, socket) do
    with %{} = change <- Load.reload(socket.assigns.change),
         %{} = review <- Reviews.get(change, socket.assigns.review.id) do
      {:noreply, assign(socket, change: change, review: review)}
    else
      nil -> {:noreply, push_navigate(socket, to: ~p"/projects")}
    end
  end

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={Load.crumbs(@change, [{"Reviews", "reviews"}, {@review.id, "reviews/#{@review.id}"}])}
    >
      <h1>Review of <code>{String.slice(@review.commit, 0, 7)}</code></h1>
      <p>
        <.run_badge state={@review.run.state} />
        <.link navigate={
          ~p"/projects/#{@change.project.name}/changes/#{Change.label(@change)}/runs/#{@review.run_id}"
        }>Review run</.link>
      </p>
      <p :if={@review.commit != @change.head_commit} class="muted">
        The branch has moved since, so this review no longer counts.
      </p>
      <p :if={!@review.completed_at} class="muted">This review has no result.</p>
      <.findings :if={@review.completed_at} findings={@review.findings} />
    </.page>
    """
  end
end
