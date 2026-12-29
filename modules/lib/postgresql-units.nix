# NixOS creates databases and roles in postgresql-setup, after the server starts.
# Consumers must order after and require both units, or first boot can race.
[
  "postgresql.service"
  "postgresql-setup.service"
]
