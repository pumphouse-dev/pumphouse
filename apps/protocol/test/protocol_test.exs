defmodule ProtocolTest do
  use ExUnit.Case, async: true

  {:ok, modules} = :application.get_key(:protocol, :modules)

  @messages Enum.filter(modules, fn module ->
              Code.ensure_loaded!(module)
              function_exported?(module, :fields, 0)
            end)

  @commit String.duplicate("a", 40)
  @texts [
           @commit,
           "sha256:" <> String.duplicate("b", 64),
           "shop",
           "0042",
           "changes/0042",
           "org/shop",
           "/health"
         ] ++
           ["2026-12-29T00:00:00Z", String.duplicate("t", 43), "gemini-3.8-flash"]

  test "there are messages to check" do
    assert length(@messages) > 15
  end

  for module <- @messages do
    @module module

    test "#{inspect(module)} survives a round trip" do
      data = sample(@module)
      assert {:ok, message} = Protocol.Codec.decode(@module, data)
      assert message |> Protocol.Codec.encode() |> JSON.encode!() |> JSON.decode!() == data
    end

    test "#{inspect(module)} refuses unknown fields" do
      assert {:error, "unknown field" <> _} =
               Protocol.Codec.decode(@module, Map.put(sample(@module), "extra", 1))
    end

    test "#{inspect(module)} refuses missing, wrong, and oversized values" do
      for {name, type, options} <- @module.fields() do
        key = Atom.to_string(name)
        data = sample(@module)

        unless options[:optional] do
          assert {:error, _} = Protocol.Codec.decode(@module, Map.delete(data, key))
        end

        for bad <- [%{"wrong" => 1}, 1.5, oversized(type)] do
          assert {:error, _} = Protocol.Codec.decode(@module, Map.put(data, key, bad)),
                 "#{key} accepted #{inspect(bad)}"
        end
      end
    end
  end

  test "every site size can be sent, and Autopilot accepts its ratio of memory to CPU" do
    {:size, {:enum, sizes}, _options} =
      List.keyfind(Protocol.ClusterState.Project.fields(), :size, 0)

    assert sizes == Protocol.SiteSize.all()

    for size <- sizes do
      ratio =
        Protocol.SiteSize.mebibytes(size) / 1024 / (Protocol.SiteSize.millicores(size) / 1000)

      assert ratio >= 1 and ratio <= 6.5
    end
  end

  test "text must be valid and free of null bytes" do
    for bad <- [<<255>>, "a" <> <<0>>] do
      assert {:error, _} =
               Protocol.Codec.decode(Protocol.Instruction, %{
                 "id" => 1,
                 "author" => "a",
                 "text" => bad
               })
    end
  end

  test "project names follow the hostname rules" do
    for good <- ["abc", "a-b-c", "shop2"], do: assert(Protocol.Types.project?(good))

    for bad <- [
          "ab",
          "2shop",
          "shop-",
          "a--b",
          "Shop",
          "a_b",
          String.duplicate("a", 41),
          "shop\n"
        ] do
      refute Protocol.Types.project?(bad), bad
    end
  end

  test "CI passes only when every job passed and an image was published" do
    result =
      struct!(Protocol.CiResult,
        commit: @commit,
        check: :success,
        image: :success,
        publish: :success,
        digest: "d"
      )

    assert Protocol.CiResult.passed?(result)
    refute Protocol.CiResult.passed?(%{result | digest: nil})
    refute Protocol.CiResult.passed?(%{result | check: :failure})
    refute Protocol.CiResult.passed?(%{result | publish: :skipped})
  end

  defp sample(module) do
    Map.new(module.fields(), fn {name, type, _options} -> {Atom.to_string(name), value(type)} end)
  end

  defp value({:string, _max}), do: "text"

  defp value({:format, max, pattern}),
    do: Enum.find(@texts, &(Regex.match?(pattern, &1) and byte_size(&1) <= max))

  defp value({:integer, range}), do: range.first
  defp value(:boolean), do: true
  defp value({:enum, [first | _]}), do: Atom.to_string(first)
  defp value({:list, type, _max}), do: [value(type)]
  defp value({:message, module}), do: sample(module)

  defp oversized({:string, max}), do: String.duplicate("a", max + 1)
  defp oversized({:format, max, _pattern}), do: String.duplicate("a", max + 1)
  defp oversized({:integer, range}), do: range.last + 1
  defp oversized({:list, type, max}), do: List.duplicate(value(type), max + 1)
  defp oversized(_type), do: "not allowed"
end
