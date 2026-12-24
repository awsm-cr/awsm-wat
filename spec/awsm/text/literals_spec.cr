require "../../spec_helper"

private alias Literals = Awsm::Text::Literals

private def f32(text : String) : UInt32?
  Literals.float32?(text).try(&.unsafe_as(UInt32))
end

private def f64(text : String) : UInt64?
  Literals.float64?(text).try(&.unsafe_as(UInt64))
end

describe Awsm::Text::Literals do
  it "reads unsigned integers" do
    Literals.unsigned?("1_000").should eq(1000)
    Literals.unsigned?("0xfF").should eq(255)
    Literals.unsigned?("18446744073709551615").should eq(UInt64::MAX)
    ["18446744073709551616", "", "_1", "1_", "1__0", "0x", "-1", "1a"].each do |text|
      Literals.unsigned?(text).should be_nil
    end
  end

  it "reads integers as signed or unsigned numbers" do
    Literals.integer?("-1", 32).should eq(0xffffffff)
    Literals.integer?("0xffffffff", 32).should eq(0xffffffff)
    Literals.integer?("-2147483648", 32).should eq(0x80000000)
    Literals.integer?("-9223372036854775808", 64).should eq(1_u64 << 63)
    Literals.integer?("+127", 8).should eq(127)
    {"4294967296", "-2147483649", "+2147483648", "- 1", "+-1"}.each do |text|
      Literals.integer?(text, 32).should be_nil
    end
  end

  it "reads special floats" do
    f32("inf").should eq(0x7f800000)
    f32("-nan").should eq(0xffc00000)
    f32("nan:0x1").should eq(0x7f800001)
    f64("nan:0xf_ffff_ffff_ffff").should eq(0x7fffffffffffffff)
    f64("-0x0p+0").should eq(1_u64 << 63)
    {"nan:0x0", "nan:0x800000", "nan:1", "infinity", "NaN"}.each { |text| f32(text).should be_nil }
  end

  it "rounds hexadecimal floats to nearest, ties to even" do
    f32("0x1.fffffep+127").should eq(0x7f7fffff)
    f32("0x1.000001p0").should eq(0x3f800000)
    f32("0x1.0000010000000000001p0").should eq(0x3f800001)
    f32("0x1.000003p0").should eq(0x3f800002)
    f32("0x1p-149").should eq(1)
    f32("0x1p-150").should eq(0)
    f32("0x1.8p-150").should eq(1)
    f64("0x1p-1074").should eq(1)
    f64("0x10").should eq(16.0.unsafe_as(UInt64))
    f64("0x1.5p+5").should eq(42.0.unsafe_as(UInt64))
  end

  it "rejects floats out of range" do
    f32("0x1p128").should be_nil
    f32("0x1.ffffffp127").should be_nil
    f32("1e39").should be_nil
    f64("1e309").should be_nil
    f64("0x1p99999999999999999999").should be_nil
  end

  it "reads decimal floats" do
    f64("1_0.2_5e-1").should eq(1.025.unsafe_as(UInt64))
    f64("5.").should eq(5.0.unsafe_as(UInt64))
    f64("1e-400").should eq(0)
    f64("0e99999999999999999999").should eq(0)
    {".5", "1e", "1__0", "1._5", ""}.each { |text| f64(text).should be_nil }
  end
end
