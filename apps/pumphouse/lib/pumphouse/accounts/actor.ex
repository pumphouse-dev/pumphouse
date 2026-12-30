defmodule Pumphouse.Accounts.Actor do
  @moduledoc """
  Who is acting, and in what role. Business functions match on the role in their heads,
  so an action that a role may not take is refused wherever it comes from.
  """

  alias Pumphouse.Accounts.{Person, Session}

  @enforce_keys [:role, :session]
  defstruct [:role, :session, :person]

  @roles [:owner, :developer, :viewer]
  def roles, do: @roles

  defguard is_developer(role) when role in [:owner, :developer]

  def new(%Session{person: nil} = session, _owner_id, _invited?),
    do: %__MODULE__{role: :viewer, session: session}

  def new(%Session{person: %Person{github_id: owner_id} = person} = session, owner_id, _invited?) do
    %__MODULE__{role: :owner, session: session, person: person}
  end

  def new(%Session{person: %Person{} = person} = session, _owner_id, invited?)
      when is_boolean(invited?) do
    role = if invited?, do: :developer, else: :viewer
    %__MODULE__{role: role, session: session, person: person}
  end

  def allowed?(%__MODULE__{role: :owner}, needed) when needed in @roles, do: true

  def allowed?(%__MODULE__{role: :developer}, needed) when needed in [:developer, :viewer],
    do: true

  def allowed?(%__MODULE__{role: :viewer}, :viewer), do: true
  def allowed?(%__MODULE__{}, needed) when needed in @roles, do: false
end
