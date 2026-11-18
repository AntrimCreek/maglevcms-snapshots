require_relative "lib/maglev_snapshots/version"

Gem::Specification.new do |spec|
  spec.name        = "maglevcms-snapshots"
  spec.version     = MaglevSnapshots::VERSION
  spec.authors     = [ "Eric R Cochran" ]
  spec.email       = [ "eric.r.cochran@gmail.com" ]
  spec.summary     = "Back up and restore the content of a Maglev CMS site"
  spec.description = "Export a Maglev site's content (site, pages, paths, published sections) to a portable " \
                     "JSON snapshot and restore it into another app, e.g. to make a staging copy of production."
  spec.homepage    = "https://github.com/AntrimCreek/maglevcms-snapshots"
  spec.metadata["source_code_uri"] = spec.homepage
  # Private for now: blocks an accidental `gem push` to rubygems.org. Remove to publish there.
  spec.metadata["allowed_push_host"] = "https://rubygems.pkg.github.com/AntrimCreek"
  spec.license     = "MIT"
  spec.required_ruby_version = ">= 3.2"

  spec.files = Dir.chdir(File.expand_path(__dir__)) do
    Dir["{app,config,db,lib}/**/*", "MIT-LICENSE", "Rakefile", "README.md"]
  end

  spec.add_dependency "maglevcms", "~> 3.1"
  spec.add_dependency "rails", ">= 7.2", "< 9"
end
