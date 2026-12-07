# Alchemy Calendar

Calendar definitions and pure conversion of a game instant into a date. This plugin starts no processes: it has no application callback, no repository of its own, and no scheduler. Revisions are stored through `Alchemy.Repo`.

The `alchemy` release includes the app with `:load`, which ships `priv/repo/migrations` without starting the app. It stays off until `:alchemy_calendar` is listed in `:alchemy_runtime, :plugins`. `ALCHEMY_PLUGINS` will arrive with #53.

Migrations do not run at boot. With the plugin enabled, migrate before start:

```
bin/alchemy eval "Alchemy.Release.migrate()"
```
