defmodule Pumphouse.Accounts do
  @moduledoc "Human sessions, who the person behind each one is, and who is invited."
  import Ecto.Query
  alias Pumphouse.Accounts.{Actor, Invitation, Person, Session, SignInAttempt}
  alias Pumphouse.{Config, GitHub, Repo, Secret, SignIn}

  @session_hours 8
  @attempt_minutes 10

  def start_viewer_session, do: start_session(nil)

  defp start_session(person) do
    token = Secret.generate()

    session =
      Repo.insert!(%Session{
        token_hash: Secret.hash(token),
        person_id: person && person.id,
        expires_at: DateTime.add(DateTime.utc_now(), @session_hours, :hour)
      })

    {token, session}
  end

  @doc "Finds who is acting. Roles are worked out each time, so a change to them applies at once."
  def actor(token) when is_binary(token) do
    query =
      from s in Session,
        where: s.token_hash == ^Secret.hash(token) and s.expires_at > ^DateTime.utc_now(),
        preload: :person

    case Repo.one(query) do
      nil -> :error
      %Session{} = session -> {:ok, actor_of(session)}
    end
  end

  def actor(_missing), do: :error

  defp actor_of(%Session{person: person} = session),
    do: Actor.new(session, Config.get().owner_github_id, invited?(person))

  defp invited?(nil), do: false

  defp invited?(%Person{github_id: github_id}),
    do: Repo.exists?(from i in Invitation, where: i.github_id == ^github_id)

  def end_session(%Session{id: id}) do
    Repo.delete_all(from s in Session, where: s.id == ^id)

    Phoenix.PubSub.broadcast(Pumphouse.PubSub, socket_id(id), %Phoenix.Socket.Broadcast{
      topic: socket_id(id),
      event: "disconnect",
      payload: %{}
    })
  end

  @doc "Everyone who is invited, with the person if they have signed in."
  def invitations, do: Repo.all(from i in Invitation, order_by: i.id, preload: :person)

  @doc "Invites a GitHub account as a developer on every project. GitHub says which ID the username has now."
  def invite(%Actor{role: :owner}, username) when is_binary(username) do
    username = username |> String.trim() |> String.trim_leading("@")
    owner_id = Config.get().owner_github_id

    with true <- Regex.match?(~r/\A[A-Za-z0-9-]{1,39}\z/, username),
         {:ok, %{id: github_id, username: username}} when github_id != owner_id <-
           GitHub.find_user(username) do
      Repo.insert(%Invitation{github_id: github_id, username: username},
        on_conflict: :nothing,
        conflict_target: :github_id
      )
      |> case do
        {:ok, %Invitation{id: nil}} -> {:error, "#{username} is already invited."}
        {:ok, %Invitation{} = invitation} -> {:ok, invitation}
      end
    else
      false -> {:error, "This is not a GitHub username."}
      {:ok, nil} -> {:error, "GitHub has no person named #{username}."}
      {:ok, %{}} -> {:error, "The owner needs no invitation."}
      {:error, _reason} -> {:error, "GitHub could not be reached. Try again."}
    end
  end

  def invite(%Actor{}, _username), do: {:error, :forbidden}

  @doc "Takes an invitation back. The person's sessions end, which closes every page that they have open."
  def revoke(%Actor{role: :owner}, %Invitation{id: id, github_id: github_id}) do
    {:ok, sessions} =
      Repo.transact(fn ->
        Repo.delete_all(from i in Invitation, where: i.id == ^id)

        {:ok,
         Repo.all(
           from s in Session, join: p in assoc(s, :person), where: p.github_id == ^github_id
         )}
      end)

    Enum.each(sessions, &end_session/1)
  end

  def revoke(%Actor{}, %Invitation{}), do: {:error, :forbidden}

  @doc "The name that closes every LiveView connection of a session."
  def socket_id(session_id) when is_integer(session_id), do: "session:#{session_id}"

  @doc "Starts a sign in. The caller keeps `state` in the browser's own cookie."
  def start_sign_in do
    config = Config.get()
    state = Secret.generate()
    verifier = Secret.generate()

    Repo.insert!(%SignInAttempt{
      state_hash: Secret.hash(state),
      verifier: verifier,
      expires_at: DateTime.add(DateTime.utc_now(), @attempt_minutes, :minute)
    })

    query =
      URI.encode_query(
        client_id: config.oauth_client_id,
        redirect_uri: Config.app_url(config) <> "/session/github",
        state: state,
        code_challenge: Base.url_encode64(Secret.hash(verifier), padding: false),
        code_challenge_method: "S256",
        allow_signup: "false"
      )

    {"https://github.com/login/oauth/authorize?" <> query, state}
  end

  @doc "Finishes a sign in, if `state` matches this browser's own unfinished attempt."
  def finish_sign_in(state, browser_state, code)
      when is_binary(state) and is_binary(browser_state) and is_binary(code) do
    with true <- Secret.equal?(state, browser_state),
         %SignInAttempt{verifier: verifier} <- take_attempt(state),
         {:ok, %{id: github_id, username: username}} <- SignIn.identify(code, verifier) do
      person =
        Repo.insert!(%Person{github_id: github_id, username: username},
          on_conflict: [set: [username: username, updated_at: DateTime.utc_now()]],
          conflict_target: :github_id,
          returning: true
        )

      {:ok, start_session(person)}
    else
      _ -> {:error, :refused}
    end
  end

  def finish_sign_in(_state, _browser_state, _code), do: {:error, :refused}

  defp take_attempt(state) do
    query = from a in SignInAttempt, where: a.state_hash == ^Secret.hash(state), select: a

    case Repo.delete_all(query) do
      {1, [%SignInAttempt{} = attempt]} ->
        if DateTime.after?(attempt.expires_at, DateTime.utc_now()), do: attempt

      _ ->
        nil
    end
  end

  def delete_expired do
    now = DateTime.utc_now()
    Repo.delete_all(from s in Session, where: s.expires_at <= ^now)
    Repo.delete_all(from a in SignInAttempt, where: a.expires_at <= ^now)
    :ok
  end
end
