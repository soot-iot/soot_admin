defmodule SootAdmin.FormatTest do
  use ExUnit.Case, async: true

  alias SootAdmin.Format

  test "value/1 always returns text" do
    assert Format.value(nil) == "—"
    assert Format.value(~U[2026-04-27 12:00:01.123456Z]) == "2026-04-27T12:00:01.123Z"
    assert Format.value(~N[2026-04-27 12:00:01.123456]) == "2026-04-27T12:00:01.123"
    assert Format.value(~D[2026-04-27]) == "2026-04-27"
    assert Format.value(42) == "42"
    assert Format.value(true) == "true"
    assert Format.value(:operational) == "operational"
    assert Format.value("outdoor") == "outdoor"
    assert Format.value(<<255, 0, 1>>) == "0xff0001"
    assert Format.value(%{"a" => 1}) == ~s|{"a":1}|
    assert Format.value(%{}) == "{}"
    assert Format.value({:odd, 1}) == "{:odd, 1}"
    assert Format.value(Decimal.new("1.50")) == "1.50"
  end

  test "floats are printed with six significant digits" do
    assert Format.value(0.0) == "0.0"
    assert Format.value(0.10000000149011612) == "0.1"
    assert Format.value(21.5) == "21.5"
    assert Format.value(-3.14159265) == "-3.14159"
    assert Format.value(123_456.789) == "123457.0"
    assert Format.value(1.0e-9) == "1.0e-9"
    assert Format.value(12_345_678.9) == "12345679.0"
  end
end
