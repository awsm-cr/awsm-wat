module Awsm::Text
  # :nodoc:
  # Where a `(@custom …)` annotation puts its section relative to the others.
  module CustomPlacement
    extend self

    # Sections by the name annotations use for them.
    NAMES = {
      "type"      => AST::SectionKind::Type,
      "import"    => AST::SectionKind::Import,
      "func"      => AST::SectionKind::Function,
      "table"     => AST::SectionKind::Table,
      "memory"    => AST::SectionKind::Memory,
      "tag"       => AST::SectionKind::Tag,
      "global"    => AST::SectionKind::Global,
      "export"    => AST::SectionKind::Export,
      "start"     => AST::SectionKind::Start,
      "elem"      => AST::SectionKind::Element,
      "datacount" => AST::SectionKind::DataCount,
      "code"      => AST::SectionKind::Code,
      "data"      => AST::SectionKind::Data,
      "first"     => AST::SectionKind::Type,
      "last"      => AST::SectionKind::Data,
    }

    # The section that precedes a custom one placed before *name*, or `nil` if
    # it comes first.
    def before(name : String) : AST::SectionKind?
      kind = NAMES[name]
      kind.type? ? nil : AST::SectionKind.new(kind.value - 1)
    end

    # The section that precedes a custom one placed after *name*.
    def after(name : String) : AST::SectionKind?
      NAMES[name]
    end

    # The placement that puts a custom section after *kind*.
    def to_wat(kind : AST::SectionKind?) : String
      kind ? "(after #{NAMES.key_for(kind)})" : "(before first)"
    end
  end
end
