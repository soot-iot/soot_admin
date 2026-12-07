defmodule SootAdmin.Test.Accounts do
  @moduledoc false
  use Ash.Domain, otp_app: :soot_admin, validate_config_inclusion?: false

  resources do
    resource SootAdmin.Test.User
  end
end

defmodule SootAdmin.Test.User do
  @moduledoc """
  Stand-in for the `ash_authentication` user `mix soot.install`
  generates: a password user carrying the `role` and `tenant_id` the
  Soot resource policies match on.
  """
  use Ash.Resource,
    otp_app: :soot_admin,
    domain: SootAdmin.Test.Accounts,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshAuthentication]

  ets do
    private? false
  end

  attributes do
    uuid_primary_key :id
    attribute :email, :ci_string, allow_nil?: false, public?: true
    attribute :hashed_password, :string, allow_nil?: false, sensitive?: true
    attribute :role, :atom, public?: true
    attribute :tenant_id, :uuid, public?: true
  end

  identities do
    identity :unique_email, [:email], pre_check_with: SootAdmin.Test.Accounts
  end

  authentication do
    session_identifier(:unsafe)

    strategies do
      password :password do
        identity_field(:email)
        sign_in_tokens_enabled?(false)
      end
    end
  end

  actions do
    defaults [:read]
  end
end
