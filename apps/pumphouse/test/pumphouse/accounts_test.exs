defmodule Pumphouse.AccountsTest do
  use Pumphouse.Case
  alias Pumphouse.Accounts
  alias Pumphouse.Accounts.Invitation

  defp role(id, username) do
    {:ok, {token, _session}} = sign_in(id, username)
    {:ok, actor} = Accounts.actor(token)
    actor.role
  end

  test "an invitation belongs to the account and not to its username" do
    Fake.set_user("sam", 9)
    {:ok, _} = Accounts.invite(actor(), "sam")
    assert role(9, "sam") == :developer

    # The person renames their account, and someone else takes the old username.
    assert role(9, "samantha") == :developer
    assert role(10, "sam") == :viewer
    # The same is true of the owner.
    assert role(1, "renamed") == :owner
    assert role(11, "owner") == :viewer
    assert [%{username: "sam", person: %{username: "samantha"}}] = Accounts.invitations()
  end

  test "an invitation takes effect in a session that is already open" do
    {:ok, {token, _session}} = sign_in(9, "sam")
    assert {:ok, %{role: :viewer}} = Accounts.actor(token)
    Fake.set_user("sam", 9)
    {:ok, _} = Accounts.invite(actor(), "sam")
    assert {:ok, %{role: :developer}} = Accounts.actor(token)
  end

  test "a revoked person's sessions end, and signing in again makes them a viewer" do
    Fake.set_user("sam", 9)
    {:ok, invitation} = Accounts.invite(actor(), "sam")
    {:ok, {token, _session}} = sign_in(9, "sam")
    {:ok, {owner, _session}} = sign_in(1, "owner")
    :ok = Accounts.revoke(actor(), invitation)
    assert Accounts.actor(token) == :error
    assert {:ok, %{role: :owner}} = Accounts.actor(owner)
    assert role(9, "sam") == :viewer
  end

  test "only the owner invites and revokes" do
    {:ok, invitation} = Accounts.invite(actor(), "dev")

    for role <- [:developer, :viewer] do
      assert Accounts.invite(actor(role), "dev") == {:error, :forbidden}
      assert Accounts.revoke(actor(role), invitation) == {:error, :forbidden}
    end

    assert Repo.aggregate(Invitation, :count) == 1
  end

  test "nobody is invited while GitHub cannot be reached" do
    Fake.fail(:find_user)
    assert {:error, "GitHub could not be reached" <> _} = Accounts.invite(actor(), "dev")
    assert Accounts.invitations() == []
  end
end
