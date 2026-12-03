# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.OrderedDecimal do
  @moduledoc false

  @format "ordered_decimal_v1"
  @zero "!1"
  @legacy ~r/\A-?[0-9]+(?:\.[0-9]+)?\z/
  @reflected ~r/\A[0-9:]+\z/
  # Capping the returned exponent at zero expands positive powers of ten.
  # Bound that expansion by Decimal's default normal-output digit limit.
  @max_expansion 6_178

  def format, do: @format

  def encode(%Decimal{coef: 0}), do: @zero

  def encode(%Decimal{sign: sign, coef: coefficient, exp: exponent})
      when sign in [-1, 1] and is_integer(coefficient) and coefficient > 0 and
             is_integer(exponent) do
    digits = Integer.to_string(coefficient)
    adjusted = exponent + byte_size(digits) - 1
    normalized = String.trim_trailing(digits, "0")

    if adjusted - byte_size(normalized) + 1 > @max_expansion do
      raise ArgumentError, "decimal integral expansion exceeds the storage limit"
    end

    # The exponent comes first. The trailing slash sorts below every digit,
    # so a significand prefix precedes its extensions.
    magnitude = encode_exponent(adjusted) <> normalized <> "/"
    if sign == 1, do: "!2" <> magnitude, else: "!0" <> reflect(magnitude)
  end

  def decode(@zero), do: {:ok, Decimal.new(0)}
  def decode("!2" <> magnitude = key), do: decode_magnitude(magnitude, 1, key)

  def decode("!0" <> magnitude = key) do
    if Regex.match?(@reflected, magnitude),
      do: decode_magnitude(reflect(magnitude), -1, key),
      else: :error
  end

  def decode(_value), do: :error

  def decode_legacy(text) when is_binary(text) do
    if Regex.match?(@legacy, text) do
      # The captured text already carries every digit and has no exponent token.
      case Decimal.parse(text, max_digits: :infinity, max_exponent: :infinity) do
        {%Decimal{} = value, ""} -> {:ok, value}
        _ -> :error
      end
    else
      :error
    end
  end

  def decode_legacy(_value), do: :error

  defp encode_exponent(exponent) do
    digits = Integer.to_string(abs(exponent))
    unsigned = String.duplicate("1", byte_size(digits)) <> "0" <> digits
    if exponent < 0, do: "0" <> reflect(unsigned), else: "1" <> unsigned
  end

  defp decode_magnitude(magnitude, sign, key) do
    with {:ok, adjusted, significand} <- decode_exponent(magnitude),
         {coefficient, "/"} when coefficient > 0 <- Integer.parse(significand),
         exponent = adjusted - byte_size(significand) + 2,
         true <- exponent <= @max_expansion,
         value = Decimal.new(sign, coefficient * 10 ** max(exponent, 0), min(exponent, 0)),
         ^key <- encode(value) do
      {:ok, value}
    else
      _ -> :error
    end
  end

  defp decode_exponent("1" <> rest), do: decode_unsigned(rest)

  defp decode_exponent("0" <> rest) do
    # Split on the reflected separator before reflecting the exponent digits.
    case :binary.split(rest, "9") do
      [count, rest] when byte_size(count) > 0 ->
        size = byte_size(count)

        with true <- count == :binary.copy("8", size),
             <<digits::binary-size(^size), significand::binary>> <- rest,
             true <- Regex.match?(@reflected, digits),
             {exponent, ""} when exponent > 0 <- Integer.parse(reflect(digits)) do
          {:ok, -exponent, significand}
        else
          _ -> :error
        end

      _ ->
        :error
    end
  end

  defp decode_exponent(_bytes), do: :error

  defp decode_unsigned(bytes) do
    with [count, rest] when byte_size(count) > 0 <- :binary.split(bytes, "0"),
         size = byte_size(count),
         true <- count == :binary.copy("1", size),
         <<digits::binary-size(^size), significand::binary>> <- rest,
         {exponent, ""} when exponent >= 0 <- Integer.parse(digits) do
      {:ok, exponent, significand}
    else
      _ -> :error
    end
  end

  # Reflect ASCII digits (0 <-> 9) and the terminator (/ <-> :).
  defp reflect(bytes), do: for(<<byte <- bytes>>, into: <<>>, do: <<105 - byte>>)
end
