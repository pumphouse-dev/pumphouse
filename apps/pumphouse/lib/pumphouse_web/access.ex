defmodule PumphouseWeb.Access do
  @moduledoc """
  The role that each page and each LiveView event needs. An event that is not listed here is
  refused for everyone, so a new one cannot be forgotten.
  """

  alias PumphouseWeb.{
    ChangeLive,
    ChangesLive,
    CommentsLive,
    EnvironmentLive,
    InboxLive,
    InvitationsLive,
    NewProjectLive,
    PreviewLive,
    ProjectLive,
    ReleaseApprovalsLive,
    ReleaseLive,
    RunLive,
    SettingsLive,
    StageLive
  }

  @pages %{
    InboxLive => :developer,
    InvitationsLive => :owner,
    NewProjectLive => :owner,
    SettingsLive => :owner
  }

  @events %{
    InboxLive => %{
      "continue" => :developer,
      "send_failure" => :developer,
      "rerun" => :developer
    },
    CommentsLive => %{"comment" => :developer},
    InvitationsLive => %{"invite" => :owner, "revoke" => :owner},
    NewProjectLive => %{"validate" => :owner, "create" => :owner},
    SettingsLive => %{"set_limits" => :owner, "delete" => :owner},
    ProjectLive => %{"create_change" => :developer},
    ChangesLive => %{"create_change" => :developer},
    ChangeLive => %{
      "instruct" => :developer,
      "continue" => :developer,
      "stop" => :developer,
      "send_failure" => :developer,
      "rerun" => :developer,
      "close" => :developer,
      "approve" => :developer,
      "reject" => :developer
    },
    PreviewLive => %{"approve" => :developer, "reject" => :developer, "wake" => :developer},
    ReleaseLive => %{"retry" => :developer},
    ReleaseApprovalsLive => %{"approve" => :developer},
    EnvironmentLive => %{"wake" => :developer, "rollback" => :developer},
    StageLive => %{"approve" => :developer, "reject" => :developer},
    RunLive => %{"instruct" => :developer, "continue" => :developer, "stop" => :developer}
  }

  def events, do: @events
  def page_role(view) when is_atom(view), do: Map.get(@pages, view, :viewer)

  def event_role(view, event) when is_atom(view) and is_binary(event),
    do: get_in(@events, [view, event])
end
