package main

import (
	"math"
	"math/bits"
	"strconv"

	"github.com/mewhhaha/ts-goose/tools/port/host"
)

func out(s string)       { host.WriteStdout(s + "\n") }
func i(v int64) string   { return strconv.FormatInt(v, 10) }
func u(v uint64) string  { return strconv.FormatUint(v, 10) }
func f(v float64) string { return strconv.FormatFloat(v, 'g', -1, 64) }

type small uint8

func shifts[T int8 | int16 | int32 | int64 | uint8 | uint16 | uint32 | uint64](v T, ns ...uint) string {
	s := ""
	for _, n := range ns {
		s += i(int64(v<<n)) + "/" + i(int64(v>>n)) + " "
	}
	return s
}

func main() {
	var a uint8 = 250
	a += 10
	var b int8 = 127
	b++
	var c int16 = -32768
	c--
	var d uint16 = 0
	d--
	var e int32 = math.MaxInt32
	e += 2
	var g uint32 = 1 << 31
	g *= 2
	var h int64 = math.MaxInt64
	h++
	var j uint64 = 0
	j--
	out(i(int64(a)) + " " + i(int64(b)) + " " + i(int64(c)) + " " + i(int64(d)) + " " + i(int64(e)) + " " + i(int64(g)) + " " + i(h) + " " + u(j))
	out(shifts(int8(-77), 0, 1, 3, 7, 8, 40))
	out(shifts(int16(-7777), 0, 1, 3, 15, 16, 70))
	out(shifts(int32(-777777777), 0, 1, 3, 31, 32, 70))
	out(shifts(int64(-777777777777777777), 0, 1, 3, 63, 64, 70))
	out(shifts(uint8(201), 0, 1, 7, 8, 64))
	out(shifts(uint16(50001), 0, 1, 15, 16, 64))
	out(shifts(uint32(4000000001), 0, 1, 31, 32, 64))
	out(shifts(uint64(math.MaxUint64-5), 0, 1, 63, 64, 65))
	x, y := -17, 5
	out(i(int64(x/y)) + " " + i(int64(x%y)) + " " + i(int64(x&y)) + " " + i(int64(x|y)) + " " + i(int64(x^y)) + " " + i(int64(x&^y)) + " " + i(int64(^x)))
	uu := uint32(17)
	out(u(uint64(uu/5)) + " " + u(uint64(uu%5)) + " " + u(uint64(-uu)) + " " + u(uint64(^uu)))
	s := small(200)
	s += 100
	out(u(uint64(s)) + " " + u(uint64(uint8(300&0xff)+uint8(s))))
	k := 3
	out(i(int64(uint32(1)<<k)) + " " + i(1<<k) + " " + i(int64(1<<uint(k)|x)))
	fl := []float64{0, 1, -1.5, 0.1, 1e21, 1e20, 123456789, 1e-7, 3.14159265358979, math.MaxFloat64, math.SmallestNonzeroFloat64, math.Inf(1), math.Inf(-1), math.NaN(), 5e-324, 0.000001, 100}
	for _, v := range fl {
		out(f(v) + " " + strconv.FormatFloat(v, 'e', 3, 64) + " " + strconv.FormatFloat(v, 'f', 2, 64))
	}
	out(f(math.Copysign(0, -1)) + " " + strconv.FormatFloat(float64(float32(0.1)), 'g', -1, 32) + " " + f(float64(float32(0.1))))
	out(f(math.Sqrt(2)) + " " + f(math.Floor(-1.5)) + " " + f(math.Ceil(1.2)) + " " + f(math.Trunc(-1.7)) + " " + f(math.Mod(-7, 3)) + " " + f(math.Pow(2, 0.5)) + " " + f(math.Abs(-3)))
	out(i(int64(f64(3.99))) + " " + i(int64(f64(-3.99))) + " " + u(uint64(uint32(f64(4e9)))) + " " + f(float64(x)/2))
	for _, t := range []string{"12", "-9223372036854775808", "9223372036854775808", "0x1F", "1e3", "abc", "", "1_000"} {
		v, err := strconv.ParseInt(t, 0, 64)
		msg := "ok"
		if err != nil {
			msg = err.Error()
		}
		out(i(v) + " " + msg)
		w, err := strconv.ParseFloat(t, 64)
		msg = "ok"
		if err != nil {
			msg = err.Error()
		}
		out(f(w) + " " + msg)
	}
	for _, t := range []string{"0.1", "1.7976931348623157e308", "2.2250738585072011e-308", "123456789012345678901234567890", "1e400", ".5", "0x1p-2", "9007199254740993", "NaN", "-Inf"} {
		w, _ := strconv.ParseFloat(t, 64)
		out(f(w))
	}
	out(strconv.FormatInt(-255, 16) + " " + strconv.FormatInt(35, 36) + " " + strconv.FormatUint(255, 2))
	out(i(int64(bits.Len32(255))) + " " + i(int64(bits.TrailingZeros64(8))) + " " + i(int64(bits.OnesCount64(0xff0f))) + " " + i(int64(bits.LeadingZeros32(1))) + " " + u(bits.RotateLeft64(1, 65)) + " " + u(bits.ReverseBytes64(1)) + " " + i(int64(bits.TrailingZeros32(0))) + " " + i(int64(bits.TrailingZeros8(16))))
	hi, lo := bits.Mul64(math.MaxUint64, 12345678901234567890)
	out(u(hi) + " " + u(lo))
	q, r := bits.Div64(5, 7, 11)
	out(u(q) + " " + u(r))
	sum, carry := bits.Add64(math.MaxUint64, 2, 1)
	out(u(sum) + " " + u(carry))
	nan := math.NaN()
	out(strconv.FormatBool(nan == nan) + strconv.FormatBool(nan != nan) + strconv.FormatBool(nan < 1) + strconv.FormatBool(!(nan < 1)))
	out(u(math.Float64bits(-2.5)) + " " + f(math.Float64frombits(4611686018427387904)))
	out(i(int64(int8(a+200))) + " " + i(int64(uint8(e))) + " " + i(int64(int32(^g))))
	z := 7
	z <<= 2
	z |= 1
	z &^= 4
	z ^= 3
	z %= 6
	out(i(int64(z)))
	out(i(min(int64(3), 2)) + f(max(1.5, 2.5, 2)))
}

func f64(v float64) float64 { return v }
