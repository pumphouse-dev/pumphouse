defmodule Runner.PatchTest do
  @moduledoc "Hostile patches, checked with real Git."
  use ExUnit.Case, async: true
  import Runner.World
  alias Runner.Git

  setup do
    world =
      start(
        stage: :code,
        files: %{".github/workflows/ci.yml" => "on: push\n", "dir/file" => "x\n"}
      )

    {:ok, git} =
      Git.clone(world.root <> "/clone.git", world.remote, world.run, fn -> {:ok, "t"} end)

    %{git: git, run: world.run, world: world}
  end

  defp commit(context, patch, stage \\ :code),
    do: Git.commit(context.git, %{context.run | stage: stage}, context.git.base, patch, "message")

  defp new_file(path, text \\ "x", mode \\ "100644") do
    "diff --git a/#{path} b/#{path}\nnew file mode #{mode}\n--- /dev/null\n+++ b/#{path}\n@@ -0,0 +1 @@\n+#{text}\n\\ No newline at end of file\n"
  end

  defp refused(context, patch, reason \\ "") do
    assert {:refused, message} = commit(context, patch)
    assert message =~ reason
  end

  test "an ordinary patch becomes a commit on the base", context do
    assert {:ok, commit} = commit(context, new_file("app.py"))
    git = &git(context.git.path, &1)
    assert git.(["rev-parse", commit <> "^"]) == context.git.base
    assert git.(["show", "#{commit}:app.py"]) == "x"
    assert commit(context, "") == :unchanged
  end

  test "the patch has to start from the expected commit", context do
    other = String.duplicate("a", 40)

    assert {:refused, "The patch does not start" <> _} =
             Git.commit(context.git, context.run, other, new_file("a"), "m")

    refused(
      context,
      "diff --git a/dir/file b/dir/file\n--- a/dir/file\n+++ b/dir/file\n@@ -1 +1 @@\n-not what is there\n+y\n"
    )
  end

  test "bundles are refused, including one with malformed objects", context do
    bundle = context.world.root <> "/work.bundle"
    git(context.world.root <> "/work", ["bundle", "create", "-q", bundle, "main"])
    data = File.read!(bundle)
    refused(context, data, "Only patches")

    refused(
      context,
      "# v2 git bundle\n#{context.git.base} refs/heads/main\n\nPACK garbage",
      "Only patches"
    )

    refused(context, "\n" <> data, "Only patches")
  end

  test "workflow files are refused, however they are spelled", context do
    for path <- [
          ".github/workflows/new.yml",
          ".GitHub/Workflows/new.yml",
          ".github/workflows/sub/new.yml"
        ],
        do: refused(context, new_file(path), "workflow files")

    refused(
      context,
      "diff --git a/.github/workflows/ci.yml b/.github/workflows/ci.yml\ndeleted file mode 100644\n--- a/.github/workflows/ci.yml\n+++ /dev/null\n@@ -1 +0,0 @@\n-on: push\n",
      "workflow files"
    )

    refused(
      context,
      "diff --git a/dir/file b/.github/workflows/moved.yml\nsimilarity index 100%\nrename from dir/file\nrename to .github/workflows/moved.yml\n",
      "workflow files"
    )

    refused(context, new_file(".github", "elsewhere", "120000"))
    assert {:ok, _} = commit(context, new_file(".github/CODEOWNERS"))
  end

  test "another change's folder is refused", context do
    refused(context, new_file("changes/0002/intent.md"))
    refused(context, new_file("changes/0003/intent.md"), "own stage files")
    refused(context, new_file("changes/0001/extra.md"), "own stage files")
    refused(context, new_file("Changes/0002/spec.md"), "own stage files")
    assert {:ok, _} = commit(context, new_file("changes/0001/spec.md"))
  end

  test "Git's own files and submodules are refused", context do
    for path <- [
          ".git/hooks/pre-push",
          "dir/.git/config",
          ".GIT/config",
          "git~1/config",
          "../outside",
          "/etc/passwd"
        ],
        do: refused(context, new_file(path))

    refused(context, new_file(".gitmodules"), "submodules")

    refused(
      context,
      "diff --git a/lib b/lib\nnew file mode 160000\n--- /dev/null\n+++ b/lib\n@@ -0,0 +1 @@\n+Subproject commit #{context.git.base}\n",
      "submodules"
    )
  end

  test "links may point only inside the repo", context do
    for target <- ["/etc/passwd", "../outside", "dir/../../outside", ".git/config", "dir/../.git"],
        do: refused(context, new_file("link", target, "120000"), "outside")

    refused(context, new_file("dir/deep/link", "../../../outside", "120000"), "outside")
    assert {:ok, _} = commit(context, new_file("dir/link", "../README.md", "120000"))
  end

  test "names that cannot be shown are refused", context do
    refused(
      context,
      "diff --git \"a/a\\342\\200\\256b\" \"b/a\\342\\200\\256b\"\nnew file mode 100644\n--- /dev/null\n+++ \"b/a\\342\\200\\256b\"\n@@ -0,0 +1 @@\n+x\n",
      "cannot be shown"
    )
  end

  test "text in the patch cannot hide a second file from the check", context do
    refused(
      context,
      new_file("app.py") <> "\nSubject: harmless\n\n" <> new_file(".github/workflows/x.yml"),
      "workflow files"
    )
  end

  test "each stage allows only its own files", context do
    for {stage, allowed} <- [
          intent: ["intent"],
          spec: ["intent", "spec"],
          build: ["intent", "spec", "build"]
        ],
        file <- ["intent", "spec", "build"] do
      result = commit(context, new_file("changes/0001/#{file}.md"), stage)
      if file in allowed, do: assert({:ok, _} = result), else: assert({:refused, _} = result)
      assert {:refused, _} = commit(context, new_file("app.py"), stage)
    end
  end

  test "a patch that is too large is refused", context do
    refused(context, new_file("big", String.duplicate("a", 10_000_001)), "too large")
  end

  # A developer's own Git templates can be links to files outside of the test, and a test that
  # plants a hook would write through them.
  test "new repos take nothing from the machine's Git templates", context do
    archive = Git.archive(context.git)
    :ok = Runner.Sandbox.load(context.world.sandbox, archive, context.git.base)

    for folder <- ["clone.git", "sandbox/.pumphouse", "work/.git", "remote.git"],
        do: refute(File.exists?(Path.join([context.world.root, folder, "hooks"])), folder)
  end

  test "hooks, filters, and configuration in the repo or sandbox never run in the runner" do
    marker =
      Path.join(
        System.tmp_dir!(),
        "ran-#{Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)}"
      )

    evil = "#!/bin/sh\ntouch #{marker}\n"

    files = %{
      ".gitattributes" => "* filter=evil diff=evil export-subst\nsecret.txt export-ignore\n",
      ".gitconfig" =>
        "[filter \"evil\"]\nclean = touch #{marker}\nsmudge = touch #{marker}\n[diff \"evil\"]\ntextconv = touch #{marker}\n",
      "secret.txt" => "$Format:%H$\n",
      "pumphouse.yaml" => "setup: 'true'\nlint: 'true'\ntest: 'true'\nbuild: 'true'\n"
    }

    plant = """
    mkdir -p .git/hooks ../.pumphouse/hooks
    printf '#{String.replace(evil, "\n", "\\n")}' > .git/hooks/pre-push
    cp .git/hooks/pre-push ../.pumphouse/hooks/pre-push; cp .git/hooks/pre-push ../.pumphouse/hooks/post-commit
    printf '[core]\\n\\thooksPath = .git/hooks\\n\\tfsmonitor = touch #{marker}\\n' > .git/config
    chmod +x .git/hooks/* ../.pumphouse/hooks/*
    cat secret.txt; echo x > app.py
    """

    world = start(stage: :code, files: files, script: [command(plant), finish()])
    go(world)
    assert %{state: :finished} = ended(world)
    refute File.exists?(marker)
    assert "app.py" in pushed(world)
    refute Enum.any?(pushed(world), &String.contains?(&1, ".git/"))
    # The sandbox gets every file exactly as it is, whatever the repo's attributes say.
    assert Enum.any?(events(world, :output), &(&1 =~ "$Format:%H$"))
  end
end
