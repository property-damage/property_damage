import Config

# Connection endpoint. PD_REDIS_URL wins (CI service container / BYO Redis);
# otherwise the dedicated docker-compose container on its default host port,
# 6390. Only docker-compose.yml reads PD_REDIS_PORT, so this file does not
# follow a changed port: set PD_REDIS_URL to match it.
config :redis_bench, redis_url: System.get_env("PD_REDIS_URL", "redis://localhost:6390")

config :logger, level: :warning
