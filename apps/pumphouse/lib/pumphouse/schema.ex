defmodule Pumphouse.Schema do
  @moduledoc "Settings that every table shares."

  defmacro __using__(_options) do
    quote do
      use Ecto.Schema
      @timestamps_opts [type: :utc_datetime_usec]
    end
  end
end
