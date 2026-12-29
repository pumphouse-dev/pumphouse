defmodule Cli.Terraform do
  @moduledoc "Applies one stack, and reads what it made."
  alias Cli.{Google, World}

  def apply(%World{} = world, stack, variables, options \\ []) when is_map(variables) do
    folder = "-chdir=" <> Path.join([world.root, "infra", stack])
    world.say.("Applying the #{stack} stack.")

    init = [
      "terraform",
      folder,
      "init",
      "-input=false",
      "-reconfigure",
      "-backend-config=bucket=#{Google.bucket(world)}"
    ]

    variables = Map.put(variables, :installation, Path.join(world.root, "installation.yaml"))
    file = Path.join([world.root, "_build", "#{stack}.auto.json"])
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, JSON.encode!(variables))

    apply = ["terraform", folder, "apply", "-input=false", "-auto-approve", "-compact-warnings"]
    apply = apply ++ ["-var-file=#{file}"] ++ Enum.map(options[:only] || [], &"-target=#{&1}")

    with {:ok, _} <- world.run.(init, []),
         {:ok, _} <- world.run.(apply, show: true) do
      outputs(world, folder)
    else
      {:error, output} -> {:error, "Terraform could not apply the #{stack} stack.\n#{output}"}
    end
  end

  # The outputs that are secret are left out, because no command needs them.
  defp outputs(world, folder) do
    with {:ok, text} <- world.run.(["terraform", folder, "output", "-json"], errors: false),
         {:ok, outputs} <- JSON.decode(text) do
      {:ok,
       for(
         {name, %{"sensitive" => false, "value" => value}} <- outputs,
         into: %{},
         do: {name, value}
       )}
    end
  end
end
