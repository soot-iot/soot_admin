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

  test "time/1 and time_ms/1: compact, UTC, no T and no Z" do
    assert Format.time(~U[2026-04-27 12:00:01.123456Z]) == "2026-04-27 12:00:01"
    assert Format.time(~N[2026-04-27 12:00:01.9]) == "2026-04-27 12:00:01"
    assert Format.time(nil) == "—"
    assert Format.time_ms(~U[2026-04-27 12:00:01.123456Z]) == "2026-04-27 12:00:01.123"
    assert Format.time_ms(~U[2026-04-27 12:00:01Z]) == "2026-04-27 12:00:01.000"
  end

  test "age/2 and span/1" do
    now = ~U[2026-04-27 12:00:00Z]
    assert Format.age(~U[2026-04-27 11:59:55Z], now) == "5s ago"
    assert Format.age(~U[2026-04-27 11:48:00Z], now) == "12m ago"
    assert Format.age(~U[2026-04-27 09:00:00Z], now) == "3h ago"
    assert Format.age(~U[2026-04-24 12:00:00Z], now) == "3d ago"
    assert Format.age(~U[2026-05-01 12:00:00Z], now) == "in 4d"
    assert Format.age(~N[2026-04-27 11:59:00], now) == "1m ago"
  end

  test "bytes/1 and count/1" do
    assert Format.bytes(512) == "512 B"
    assert Format.bytes(4096) == "4.1 kB"
    assert Format.bytes(3_200_000) == "3.2 MB"
    assert Format.bytes(8_201_347_072) == "8.2 GB"
    assert Format.bytes(nil) == "—"
    assert Format.count(999) == "999"
    assert Format.count(1_234_567) == "1\u202F234\u202F567"
    assert Format.count(nil) == "—"
  end
end
