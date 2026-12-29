# Check D, run on this machine: `mix run ../check_d.exs` from spikes/beam. The real runner uses the same loop.
key = System.fetch_env!("GEMINI_API_KEY")
dir = Path.join(System.tmp_dir!(), "spike-d-#{System.os_time()}")
File.mkdir_p!(dir)

# The model only gets these canned answers, so nothing it writes runs on this machine.
answer = fn command ->
  cond do
    command =~ "ls" and not (command =~ "python") -> JSON.encode!(%{status: 0, output: "fib.py\n"})
    command =~ "python" -> JSON.encode!(%{status: 0, output: "6765\n"})
    true -> JSON.encode!(%{status: 0, output: ""})
  end
end

prompt = "Use run_command to write fib.py that prints the 20th Fibonacci number, run it, then list the files with ls. Reply with only the number."
IO.inspect(Spike.Gemini.loop(key, prompt, answer), label: "RESULT")
