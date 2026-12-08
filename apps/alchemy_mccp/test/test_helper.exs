support = Module.concat(["Alchemy", "TestSupport"])
apply(support, :setup_database!, [[]])
ExUnit.start()
