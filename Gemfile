source "https://rubygems.org"

# Specify your gem's dependencies in maglevcms-snapshots.gemspec.
gemspec

gem "puma"
gem "sqlite3"
# To run the tests on PostgreSQL: DATABASE_URL=postgres:///maglev_snapshots_test bin/rails test
gem "pg"
gem "propshaft"
gem "image_processing", "~> 1.2"

# Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
gem "rubocop-rails-omakase", require: false

group :development, :test do
  gem "debug", ">= 1.0.0"
end
