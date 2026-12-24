module Awsm::Text
  # Converts number literals, which are written the same way in modules and
  # scripts. Methods return `nil` for text that is not a literal of the
  # requested kind or is out of its range.
  module Literals
    extend self

    # Reads an unsigned integer such as `1_000` or `0xff`.
    def unsigned?(text : String) : UInt64?
      hex = text.starts_with?("0x")
      base = hex ? 16_u64 : 10_u64
      value = 0_u64
      digit_before = false
      text.each_byte.skip(hex ? 2 : 0).each do |byte|
        if byte === '_'
          return unless digit_before
          digit_before = false
        else
          digit = byte.unsafe_chr.to_i?(base.to_i) || return
          return if value > (UInt64::MAX - digit) // base
          value = value * base + digit
          digit_before = true
        end
      end
      value if digit_before
    end

    # Reads an integer of *bits* bits, which may be written as a signed or as
    # an unsigned number. Returns its two's complement representation.
    def integer?(text : String, bits : Int32) : UInt64?
      negative = text.starts_with?('-')
      signed = negative || text.starts_with?('+')
      magnitude = unsigned?(signed ? text.lchop : text) || return
      mask = UInt64::MAX >> (64 - bits)
      limit = negative ? 1_u64 << (bits - 1) : signed ? mask >> 1 : mask
      return if magnitude > limit
      negative ? (0_u64 &- magnitude) & mask : magnitude
    end

    # Reads a 32-bit float.
    def float32?(text : String) : Float32?
      float?(text, 23, 8) { |digits| digits.to_f32? }.try(&.to_u32.unsafe_as(Float32))
    end

    # Reads a 64-bit float.
    def float64?(text : String) : Float64?
      float?(text, 52, 11) { |digits| digits.to_f64? }.try(&.unsafe_as(Float64))
    end

    # Reads a float with *fraction_bits* and *exponent_bits*, and returns its
    # representation. The block converts decimal literals.
    private def float?(text : String, fraction_bits : Int32, exponent_bits : Int32, & : String -> Float32 | Float64 | Nil) : UInt64?
      negative = text.starts_with?('-')
      text = text.lchop if negative || text.starts_with?('+')
      infinity = ((1_u64 << exponent_bits) - 1) << fraction_bits
      magnitude = if text == "inf"
                    infinity
                  elsif text == "nan"
                    infinity | 1_u64 << (fraction_bits - 1)
                  elsif text.starts_with?("nan:0x")
                    payload = unsigned?(text.lchop("nan:")) || return
                    return unless 0 < payload < 1_u64 << fraction_bits
                    infinity | payload
                  elsif text.starts_with?("0x")
                    hex_float?(text, fraction_bits, infinity)
                  else
                    number = Number.parse?(text, 10) || return
                    value = yield text.delete('_')
                    case value
                    in Float32 then value.unsafe_as(UInt32).to_u64
                    in Float64 then value.unsafe_as(UInt64)
                    in Nil
                      # Out of range, on one end or the other.
                      return unless number.zero? || number.exponent < 0
                      0_u64
                    end
                  end
      return unless magnitude
      sign = negative ? 1_u64 << (fraction_bits + exponent_bits) : 0_u64
      magnitude | sign
    end

    # Converts a hexadecimal literal, rounding to nearest and ties to even.
    private def hex_float?(text : String, fraction_bits : Int32, infinity : UInt64) : UInt64?
      number = Number.parse?(text.lchop("0x"), 16) || return
      return 0_u64 if number.zero?

      # The value is `significand * 2 ** exponent`, with the top bit of the
      # significand set.
      shift = number.significand.leading_zeros_count
      significand = number.significand << shift
      exponent = number.exponent - shift

      bias = (infinity >> (fraction_bits + 1)).to_i64
      biased = exponent + 63 + bias
      return if biased > 2 * bias
      dropped = 63 - fraction_bits
      # Subnormal numbers have the same exponent as the smallest normal ones,
      # and fewer significant bits.
      dropped += 1 - biased if biased < 1
      return 0_u64 if dropped > 64

      kept = dropped == 64 ? 0_u64 : significand >> dropped
      half = 1_u64 << (dropped - 1)
      rest = dropped == 64 ? significand : significand & ((1_u64 << dropped) - 1)
      kept += 1 if rest > half || (rest == half && (number.inexact? || kept.odd?))

      # Adding the integer bit, or a carry out of rounding, to the exponent is
      # what makes this work for all of them.
      result = biased < 1 ? kept : ((biased - 1).to_u64 << fraction_bits) + kept
      result if result < infinity
    end

    # A float literal taken apart: its value is `significand * 2 ** exponent`
    # in base 16. In base 10 only the magnitude matters, which is below 1 if
    # the exponent is negative.
    private struct Number
      # Bounds exponents so that arithmetic on them cannot overflow. No
      # literal is long enough to bring a value this extreme back into range.
      MAX_EXPONENT = 1_i64 << 40

      getter significand : UInt64
      getter exponent : Int64
      # Whether digits that did not fit the significand were not zero.
      getter? inexact : Bool

      def initialize(@significand, @exponent, @inexact)
      end

      def zero? : Bool
        @significand == 0
      end

      # Parses digits with an optional fraction and exponent.
      def self.parse?(text : String, base : Int32) : self?
        mantissa, marker, exponent_text = text.partition(base == 16 ? /p/i : /e/i)
        exponent = 0_i64
        unless marker.empty?
          exponent = exponent?(exponent_text) || return
        end
        integer, point, fraction = mantissa.partition('.')
        return unless digits?(integer, base)
        return unless fraction.empty? || digits?(fraction, base)
        base == 16 ? hexadecimal(integer, fraction, exponent) : decimal(integer, fraction, exponent)
      end

      private def self.exponent?(text : String) : Int64?
        negative = text.starts_with?('-')
        text = text.lchop if negative || text.starts_with?('+')
        return unless digits?(text, 10)
        value = text.each_char.reduce(0_i64) do |sum, char|
          char == '_' ? sum : Math.min(sum * 10 + char.to_i, MAX_EXPONENT)
        end
        negative ? -value : value
      end

      # Whether *text* consists of digits, single underscores between them
      # allowed.
      private def self.digits?(text : String, base : Int32) : Bool
        return false if text.empty? || text.starts_with?('_') || text.ends_with?('_') || text.includes?("__")
        text.each_char.all? { |char| char == '_' || char.to_i?(base) }
      end

      private def self.hexadecimal(integer, fraction, exponent) : self
        significand = 0_u64
        inexact = false
        {integer, fraction}.each_with_index do |digits, part|
          digits.each_char do |char|
            next if char == '_'
            if significand >> 60 == 0
              significand = significand << 4 | char.to_i(16)
              exponent -= 4 if part == 1
            else
              inexact ||= char != '0'
              exponent += 4 if part == 0
            end
          end
        end
        new(significand, exponent, inexact)
      end

      private def self.decimal(integer, fraction, exponent) : self
        integer = integer.delete('_').lstrip('0')
        fraction = fraction.delete('_')
        return new(1, exponent + integer.size - 1, false) unless integer.empty?
        zeros = fraction.each_char.index { |char| char != '0' }
        zeros ? new(1, exponent - zeros - 1, false) : new(0, 0, false)
      end
    end
  end
end
