defmodule Protocol.RunToken do
  @moduledoc "Proves which run a runner belongs to."
  use Protocol.Message

  message do
    field :run, Types.id()
    field :token, {:format, 100, ~r/\A[A-Za-z0-9_-]{43}\z/}
    field :expires_at, Types.timestamp()
  end
end

defmodule Protocol.RunTokens do
  @moduledoc "The first tokens of runs whose sandboxes just became ready. Each is given out once."
  use Protocol.Message

  message do
    field :tokens, {:list, {:message, Protocol.RunToken}, 1000}
  end
end

defmodule Protocol.GitHubToken do
  @moduledoc "A short lived GitHub token that works only for one project's repo."
  use Protocol.Message

  message do
    field :token, {:format, 2000, ~r/\A[A-Za-z0-9_.-]+\z/}
    field :expires_at, Types.timestamp()
  end
end
