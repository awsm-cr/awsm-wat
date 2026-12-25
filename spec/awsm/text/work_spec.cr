require "../../spec_helper"

describe Awsm::Text::Parser do
  it "stops at a limit on work" do
    text = "(module (func #{"nop " * 30_000}))"
    limit = Awsm::WorkLimit.new
    limit.apply { Awsm::Text::Parser.parse(text) }
    limit.used.should be >= 30_000
    expect_raises(Awsm::Error::WorkLimitExceeded) do
      Awsm::WorkLimit.new(29_000_u64).apply { Awsm::Text::Parser.parse(text) }
    end
  end
end
