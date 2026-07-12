defmodule Keyfob.Request do
  @moduledoc """
  A login-handoff request as held by the store.

  Both tokens are stored hashed (`token_hash` for the QR-borne request
  token, `login_hash` for the credential minted at approval); the plain
  values never touch the store.
  """

  @type state :: :pending | :approved

  @type t :: %__MODULE__{
          token_hash: binary(),
          state: state(),
          user_ref: term() | nil,
          meta: map(),
          login_hash: binary() | nil,
          login_expires_at: integer() | nil,
          inserted_at: integer(),
          expires_at: integer()
        }

  @enforce_keys [:token_hash, :state, :inserted_at, :expires_at]
  defstruct [
    :token_hash,
    :state,
    :user_ref,
    :login_hash,
    :login_expires_at,
    :inserted_at,
    :expires_at,
    meta: %{}
  ]
end
