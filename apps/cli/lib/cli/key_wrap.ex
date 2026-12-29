defmodule Cli.KeyWrap do
  @moduledoc "Wraps a private key the way that Cloud KMS imports one: AES key wrap with padding (RFC 5649), under an AES key that only the import job can read."

  @doc "Turns an RSA key in either common PEM format into the PKCS #8 bytes that Cloud KMS expects."
  def pkcs8(pem) when is_binary(pem) do
    case :public_key.pem_decode(pem) do
      [{:RSAPrivateKey, der, :not_encrypted}] ->
        algorithm = <<0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 1, 1, 1, 5, 0>>
        {:ok, tagged(0x30, <<2, 1, 0>> <> algorithm <> tagged(0x04, der))}

      [{:PrivateKeyInfo, der, :not_encrypted}] ->
        {:ok, der}

      _ ->
        :error
    end
  end

  defp tagged(tag, body) when byte_size(body) < 128, do: <<tag, byte_size(body)>> <> body

  defp tagged(tag, body) do
    length = :binary.encode_unsigned(byte_size(body))
    <<tag, 0x80 + byte_size(length)>> <> length <> body
  end

  def wrap(der, public_pem) when is_binary(der) and is_binary(public_pem) do
    aes = :crypto.strong_rand_bytes(32)
    [entry] = :public_key.pem_decode(public_pem)
    public = :public_key.pem_entry_decode(entry)

    :public_key.encrypt_public(aes, public,
      rsa_padding: :rsa_pkcs1_oaep_padding,
      rsa_oaep_md: :sha256,
      rsa_mgf1_md: :sha256
    ) <> aes_wrap(der, aes)
  end

  @doc "RFC 5649, for data longer than eight bytes."
  def aes_wrap(data, key) when byte_size(data) > 8 do
    size = byte_size(data)
    padding = rem(8 - rem(size, 8), 8)
    padded = data <> :binary.copy(<<0>>, padding)
    blocks = for <<block::binary-8 <- padded>>, do: block
    count = length(blocks)

    {first, blocks} =
      Enum.reduce(0..5, {<<0xA65959A6::32, size::32>>, blocks}, fn round, state ->
        round(state, round * count, key)
      end)

    IO.iodata_to_binary([first | blocks])
  end

  defp cipher(key) when byte_size(key) == 32, do: :aes_256_ecb
  defp cipher(key) when byte_size(key) == 24, do: :aes_192_ecb

  defp round({first, blocks}, offset, key) do
    {blocks, first} =
      blocks
      |> Enum.with_index(1)
      |> Enum.map_reduce(first, fn {block, index}, first ->
        <<high::64, low::binary-8>> =
          :crypto.crypto_one_time(cipher(key), key, first <> block, true)

        {low, <<Bitwise.bxor(high, offset + index)::64>>}
      end)

    {first, blocks}
  end
end
