# Resolved at runtime so a missing module fails when this helper runs,
# rather than when the file is compiled.
support = Module.concat(["Alchemy", "TestSupport"])
apply(support, :setup_database!, [[:alchemy_fixture_plugin]])

ExUnit.start()
