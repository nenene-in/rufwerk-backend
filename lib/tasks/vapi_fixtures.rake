namespace :vapi do
  namespace :fixtures do
    desc "Generate webhook fixtures from docs/vapi-types declarations"
    task :generate do
      require Rails.root.join("lib", "vapi", "type_fixture_generator")

      files = Vapi::TypeFixtureGenerator.new.generate
      puts "[vapi:fixtures:generate] wrote #{files.size} fixtures to test/fixtures/files/vapi"
      files.each { |file| puts "  - #{file}" }
    end
  end
end
