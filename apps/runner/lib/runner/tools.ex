defmodule Runner.Tools do
  @moduledoc "The only tools that an agent has. They act on the sandbox, and none of them can approve anything."
  alias Protocol.{Codec, Finding, Run}
  alias Runner.{Api, Contract, Loop, Sandbox}

  @command_seconds 600
  @max_findings 100

  # An agent that cannot settle a conflict says so, and a person takes over.
  def definitions(%Run{stage: :conflicts}) do
    [
      command(),
      write_file(),
      tool(
        "finish",
        "Ends your work. Every conflict has to be resolved, with no markers left.",
        %{summary: "One line that says how the conflicts were resolved"}
      ),
      tool(
        "give_up",
        "Ends your work without a result and asks a person to decide. Use it only if you cannot tell how the two sides fit together.",
        %{reason: "What a person has to decide"}
      )
    ]
  end

  def definitions(%Run{stage: :review}), do: [command(), report_findings()]

  # The fix pass pushes once, so that it leads to one review.
  def definitions(%Run{stage: stage, findings: findings}) do
    [command(), write_file(), finish(stage)] ++
      if(stage == :code and findings == [],
        do: [
          tool(
            "push_work",
            "Saves the work so far by pushing it to the change's branch. Use it during long work.",
            %{summary: "One line for the commit"}
          )
        ],
        else: []
      )
  end

  defp command do
    tool(
      "run_command",
      "Runs a shell command in the project's folder and returns its exit status and output. It is stopped after ten minutes.",
      %{command: "The command"}
    )
  end

  defp write_file do
    tool(
      "write_file",
      "Writes a whole file in the project's folder, and replaces the file if it exists.",
      %{path: "The path from the project's folder", content: "The file's text"}
    )
  end

  @doc "The tool that ends a run of this kind."
  def last(%Run{stage: :review}), do: "report_findings"
  def last(%Run{}), do: "finish"

  defp report_findings do
    text = &%{type: "string", description: &1}

    finding = %{
      type: "object",
      properties: %{
        severity: %{type: "string", enum: ["major", "moderate", "minor"]},
        path: text.("The file, as a path from the project's folder"),
        line: %{type: "integer", description: "The line, if the finding belongs to one"},
        summary: text.("The problem in one sentence of at most 500 characters"),
        detail: text.("What goes wrong and when, and what would fix it")
      },
      required: ["severity", "path", "summary", "detail"]
    }

    %{
      type: "function",
      name: "report_findings",
      description: "Ends your review and hands over its findings.",
      parameters: %{
        type: "object",
        properties: %{
          findings: %{
            type: "array",
            items: finding,
            description: "Every finding, or an empty list if there are none"
          }
        },
        required: ["findings"]
      }
    }
  end

  defp finish(:code) do
    tool(
      "finish",
      "Ends your work. This runs the project's setup, lint, test, and build commands, and returns any failure for you to fix. If they pass, the work is pushed and a pull request opens.",
      %{
        summary: "One line for the commit, such as: Add a page for orders"
      }
    )
  end

  defp finish(stage),
    do:
      tool("finish", "Ends your work and hands #{stage}.md to a person for a decision.", %{
        summary: "One line for the commit"
      })

  defp tool(name, description, parameters) do
    properties =
      Map.new(parameters, fn {name, about} -> {name, %{type: "string", description: about}} end)

    %{
      type: "function",
      name: name,
      description: description,
      parameters: %{type: "object", properties: properties, required: Map.keys(parameters)}
    }
  end

  @doc "Returns the text for the agent, or ends the run."
  def call(%Loop{} = loop, %{name: "run_command", arguments: %{"command" => command}})
      when is_binary(command) do
    with :ok <- Api.event(loop.api, :command, command),
         {:ok, result} <- Sandbox.command(loop.sandbox, command, @command_seconds),
         text = describe(result),
         :ok <- Api.event(loop.api, :output, text) do
      {:ok, loop, text}
    end
  end

  def call(%Loop{run: %Run{stage: :review}} = loop, %{
        name: "report_findings",
        arguments: %{"findings" => findings}
      })
      when is_list(findings) do
    findings
    |> Enum.reduce_while([], fn finding, valid ->
      case Codec.decode(Finding, finding) do
        {:ok, finding} -> {:cont, [finding | valid]}
        {:error, reason} -> {:halt, reason}
      end
    end)
    |> case do
      reason when is_binary(reason) ->
        {:ok, loop, "The review was not accepted. In a finding, #{reason}."}

      valid when length(valid) > @max_findings ->
        {:ok, loop, "The review was not accepted. Report at most #{@max_findings} findings."}

      valid ->
        {:reviewed, Enum.reverse(valid)}
    end
  end

  def call(%Loop{run: %Run{stage: stage}} = loop, %{
        name: "write_file",
        arguments: %{"path" => path, "content" => content}
      })
      when stage != :review and is_binary(path) and is_binary(content) do
    with :ok <- Api.event(loop.api, :command, "Write #{path}"),
         :ok <- Sandbox.write(loop.sandbox, Path.join(Sandbox.repo(loop.sandbox), path), content) do
      {:ok, loop, "Wrote #{byte_size(content)} bytes."}
    end
  end

  def call(%Loop{run: %Run{stage: :code, findings: []}} = loop, %{
        name: "push_work",
        arguments: arguments
      }) do
    case Loop.push(loop, message(loop, arguments)) do
      {:ok, loop, commit} -> with :ok <- Api.pushed(loop.api, commit), do: {:ok, loop, "Pushed."}
      :unchanged -> {:ok, loop, "There was nothing new to push."}
      {:refused, reason} -> refuse(loop, reason)
      {:error, reason} -> {:error, reason}
    end
  end

  def call(%Loop{run: %Run{stage: stage}} = loop, %{name: "finish", arguments: arguments})
      when stage != :review do
    with :ok <- check(loop) do
      case Loop.push(loop, message(loop, arguments)) do
        {:ok, loop, commit} ->
          with :ok <- Api.event(loop.api, :pushed, commit), do: {:finished, commit}

        :unchanged ->
          if loop.git.head,
            do: {:finished, loop.git.base},
            else: refuse(loop, "Nothing has changed, so there is nothing to finish.")

        {:refused, reason} ->
          refuse(loop, reason)

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:refused, reason} -> refuse(loop, reason)
      {:error, reason} -> {:error, reason}
    end
  end

  def call(%Loop{run: %Run{stage: :conflicts}}, %{
        name: "give_up",
        arguments: %{"reason" => reason}
      })
      when is_binary(reason),
      do: {:error, {:failed, "The agent could not resolve the conflicts: #{reason}"}}

  def call(%Loop{} = loop, %{name: name}),
    do: {:ok, loop, "There is no tool #{inspect(name)} that takes these arguments."}

  defp refuse(loop, reason) do
    with :ok <- Api.event(loop.api, :refused, reason),
         do: {:ok, loop, "Refused. Nothing was pushed. #{reason}"}
  end

  # A stage ends with its file in place, and the code stage ends with checks that pass.
  defp check(%Loop{run: %Run{stage: :code}} = loop) do
    with {:ok, %{status: 0, output: text}} <-
           Sandbox.command(loop.sandbox, "cat pumphouse.yaml", 30),
         {:ok, commands} <- Contract.commands(text) do
      Enum.reduce_while(commands, :ok, fn {name, command}, :ok ->
        with :ok <- Api.event(loop.api, :command, "#{name}: #{command}"),
             {:ok, result} <- Sandbox.command(loop.sandbox, command, @command_seconds),
             :ok <- Api.event(loop.api, :output, describe(result)) do
          if result.status == 0,
            do: {:cont, :ok},
            else: {:halt, {:refused, "The #{name} command failed.\n#{describe(result)}"}}
        else
          other -> {:halt, other}
        end
      end)
    else
      {:ok, %{}} -> {:refused, "The project has no pumphouse.yaml."}
      {:error, reason} when is_binary(reason) -> {:refused, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  # Remaining markers are found when the work is committed.
  defp check(%Loop{run: %Run{stage: :conflicts}}), do: :ok

  defp check(%Loop{run: %Run{stage: stage, change: change}} = loop) do
    path = "changes/#{change}/#{stage}.md"

    case Sandbox.command(loop.sandbox, "test -s #{path}", 30) do
      {:ok, %{status: 0}} -> :ok
      {:ok, _missing} -> {:refused, "Write #{path} first."}
      {:error, reason} -> {:error, reason}
    end
  end

  defp describe(%{timed_out: true, output: output}),
    do: "Stopped because it ran too long.\n#{output}"

  defp describe(%{too_much_output: true, output: output}),
    do: "Stopped because it wrote too much output.\n#{output}"

  defp describe(%{status: status, output: output}), do: "Exit status #{status}\n#{output}"

  defp message(loop, arguments) do
    line =
      with summary when is_binary(summary) <- arguments["summary"],
           do:
             summary
             |> String.replace(~r/[\p{C}\s]+/u, " ")
             |> String.trim()
             |> String.slice(0, 72)

    if line in [nil, ""] or not is_binary(line),
      do: "Update change #{loop.run.change}",
      else: line
  end
end
