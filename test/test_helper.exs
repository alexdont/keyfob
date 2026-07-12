Application.put_env(:keyfob, :pubsub, Keyfob.Test.PubSub)

{:ok, _} = Phoenix.PubSub.Supervisor.start_link(name: Keyfob.Test.PubSub)

ExUnit.start()
