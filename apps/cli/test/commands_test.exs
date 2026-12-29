defmodule Cli.CommandsTest do
  use ExUnit.Case, async: true
  alias Cli.{Cloudflare, Cluster, Destroy, Fake, KeyWrap, Settings, Up}

  @root Path.expand("../../..", __DIR__)

  for {setting, words} <- [{"offline", "make online"}, {:broken, "could not be read"}] do
    test "make up changes nothing when the setting is #{setting}" do
      {fake, world} = Fake.world(setting: unquote(setting))
      assert {:error, reason} = Up.run(world)
      assert reason =~ unquote(words) and reason =~ "nothing was changed"
      assert Fake.log(fake) == []
    end
  end

  test "a missing setting or namespace means a new installation, but a strange value does not" do
    {_, world} = Fake.world(setting: nil)
    assert Cloudflare.state(world) == {:ok, :new}
    {_, world} = Fake.world(namespace: false)
    assert Cloudflare.state(world) == {:ok, :new}
    {_, world} = Fake.world(setting: "onlin")
    assert {:error, _} = Cloudflare.state(world)
  end

  test "make up waits until a new cluster can mount secrets, but not forever" do
    {fake, world} = Fake.world(mounts_after: 3)
    assert Cluster.wait_for_secret_mounts(world, 10) == :ok
    assert Enum.count(Fake.log(fake), &match?({:sleep, _}, &1)) == 3
    {_, world} = Fake.world(mounts_after: 3)

    assert {:error, "The cluster cannot mount secrets yet" <> _} =
             Cluster.wait_for_secret_mounts(world, 2)
  end

  test "a call is tried again when Google limits it, but not forever" do
    {_, world} = Fake.world(rate_limited: 2)
    assert Cli.Google.billing_account(world) == {:ok, "A"}
    {_, world} = Fake.world(rate_limited: 100)
    assert {:error, _} = Cli.Google.billing_account(world)
  end

  test "the Worker's routes are made to fail closed" do
    {fake, world} = Fake.world()
    assert Cloudflare.fail_closed(world) == :ok
    assert Fake.get(fake).fail_open == false
  end

  test "a project is deleted once its name is typed, however often a step fails" do
    {fake, world} =
      Fake.world(
        projects: %{"shop" => :active, "blog" => :active},
        failures: 3,
        answers: ["shop"]
      )

    assert Destroy.run(world, "shop") == :ok
    assert Fake.get(fake).projects == %{"blog" => :active}
    assert Fake.said(fake) =~ "Still trying: GitHub answered 500"
  end

  test "nothing is deleted when the name is wrong or unknown, or the app is offline or silent" do
    projects = %{"shop" => :active}

    for {fields, name, words} <- [
          {[answers: ["shpo"]], "shop", "do not match"},
          {[], "other", "no project"},
          {[setting: "offline"], "shop", "make online"},
          {[app: :stopped], "shop", "did not respond"},
          {[app: :failing], "shop", "did not respond"},
          {[cluster: false], "shop", "no cluster"}
        ] do
      {fake, world} = Fake.world([projects: projects] ++ fields)
      assert {:error, reason} = Destroy.run(world, name)
      assert reason =~ words and String.downcase(reason) =~ "nothing was changed"
      assert Fake.get(fake).projects == projects
    end
  end

  test "settings that are missing or not valid are named" do
    {:ok, yaml} = YamlElixir.read_from_file(@root <> "/installation.example.yaml")
    assert {:ok, %Settings{domain: "example.com"}} = Settings.parse(yaml)

    for {path, value} <- [
          {["accepted_workflow"], "main"},
          {["owner", "github_id"], "jo"},
          {["approved_hosts"], [".example.com"]},
          {["zone"], "europe-west1-b"},
          {["domain"], nil}
        ] do
      assert {:error, reason} = Settings.parse(put_in(yaml, path, value))
      assert reason =~ Enum.join(path, ".")
    end
  end

  test "keys are wrapped as RFC 5649 says" do
    key = Base.decode16!("5840DF6E29B02AF1AB493B705BF16EA1AE8338F4DCC176A8")
    data = Base.decode16!("C37B7E6492584340BED12207808941155068F738")

    assert Base.encode16(KeyWrap.aes_wrap(data, key)) ==
             "138BDEAA9B8FA7FC61F97742E72248EE5AE6AE5360D1AE6A5F54F373FA543B6A"
  end

  test "a GitHub key becomes PKCS #8" do
    key = :public_key.generate_key({:rsa, 2048, 65_537})
    entry = :public_key.pem_entry_encode(:RSAPrivateKey, key)
    assert {:ok, der} = KeyWrap.pkcs8(:public_key.pem_encode([entry]))
    pem = :public_key.pem_encode([{:PrivateKeyInfo, der, :not_encrypted}])
    [entry] = :public_key.pem_decode(pem)
    assert :public_key.pem_entry_decode(entry) == key
    assert KeyWrap.pkcs8("not a key") == :error
  end
end
