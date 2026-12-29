{:ok, _} = Pumphouse.GitHub.Fake.start_link([])
Ecto.Adapters.SQL.Sandbox.mode(Pumphouse.Repo, :manual)
ExUnit.start(exclude: [:browser])
