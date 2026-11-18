module MaglevSnapshots
  class Error < StandardError; end

  # The file isn't a snapshot, or was made by a newer, unknown format
  class InvalidSnapshot < Error; end

  # The snapshot doesn't fit this app (e.g. its pages use sections the theme doesn't have)
  class IncompatibleSnapshot < Error
    attr_reader :problems

    def initialize(problems)
      @problems = problems
      super("The snapshot doesn't fit this app:\n#{problems.map { |problem| "  - #{problem}" }.join("\n")}")
    end
  end
end
