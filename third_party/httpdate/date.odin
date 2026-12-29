package mln_third_party_httpdate

import "core:strings"

import "mln:support"

// A date and time of an HTTP header, in GMT. `http_date_from_str` parses one,
// and `system_time_from_http_date` converts it into seconds since the Unix
// epoch.
//
// `year` comes first, so that the type takes 8 bytes.
Http_Date :: struct {
	// 1970...9999
	year: u16,
	// 0...59
	sec:  u8,
	// 0...59
	min:  u8,
	// 0...23
	hour: u8,
	// 1...31
	day:  u8,
	// 1...12
	mon:  u8,
	// 1...7
	wday: u8,
}

@(private = "file")
http_date_is_valid :: proc(self: Http_Date) -> bool {
	if !(self.sec < 60 &&
		   self.min < 60 &&
		   self.hour < 24 &&
		   self.day > 0 &&
		   self.day < 32 &&
		   self.mon > 0 &&
		   self.mon <= 12 &&
		   self.year >= 1970 &&
		   self.year <= 9999) {
		return false
	}
	// The way to seconds and back gives another date when the day does not
	// exist or falls on another weekday.
	secs := system_time_from_http_date(self) or_return
	round_trip := http_date_from_system_time(secs) or_return
	return round_trip == self
}

// The date `secs_since_epoch` seconds after the Unix epoch. `ok` is false from
// the year 10000 on.
@(private = "file")
http_date_from_system_time :: proc(secs_since_epoch: u64) -> (date: Http_Date, ok: bool) {
	if secs_since_epoch >= 253402300800 {
		return {}, false
	}

	/* 2000-03-01 (mod 400 year, immediately after feb29 */
	LEAPOCH :: i64(11017)
	DAYS_PER_400Y :: i64(365 * 400 + 97)
	DAYS_PER_100Y :: i64(365 * 100 + 24)
	DAYS_PER_4Y :: i64(365 * 4 + 1)

	days := i64(secs_since_epoch / 86400) - LEAPOCH
	secs_of_day := secs_since_epoch % 86400

	qc_cycles := days / DAYS_PER_400Y
	remdays := days % DAYS_PER_400Y

	if remdays < 0 {
		remdays += DAYS_PER_400Y
		qc_cycles -= 1
	}

	c_cycles := remdays / DAYS_PER_100Y
	if c_cycles == 4 {
		c_cycles -= 1
	}
	remdays -= c_cycles * DAYS_PER_100Y

	q_cycles := remdays / DAYS_PER_4Y
	if q_cycles == 25 {
		q_cycles -= 1
	}
	remdays -= q_cycles * DAYS_PER_4Y

	remyears := remdays / 365
	if remyears == 4 {
		remyears -= 1
	}
	remdays -= remyears * 365

	year := 2000 + remyears + 4 * q_cycles + 100 * c_cycles + 400 * qc_cycles

	months := [12]i64{31, 30, 31, 30, 31, 31, 30, 31, 30, 31, 31, 29}
	mon := i64(0)
	for mon_len in months {
		mon += 1
		if remdays < mon_len {
			break
		}
		remdays -= mon_len
	}
	mday := remdays + 1
	month: i64
	if mon + 2 > 12 {
		year += 1
		month = mon - 10
	} else {
		month = mon + 2
	}

	wday := (3 + days) % 7
	if wday <= 0 {
		wday += 7
	}

	return {
			sec = u8(secs_of_day % 60),
			min = u8((secs_of_day % 3600) / 60),
			hour = u8(secs_of_day / 3600),
			day = u8(mday),
			mon = u8(month),
			year = u16(year),
			wday = u8(wday),
		},
		true
}

// Whole seconds from the Unix epoch to `v`. `ok` is false when the month is
// outside 1 ..= 12 or the seconds do not fit an i64. Expects a year from 1970
// on.
system_time_from_http_date :: proc(v: Http_Date) -> (secs_since_epoch: u64, ok: bool) {
	leap_years := ((v.year - 1) - 1968) / 4 - ((v.year - 1) - 1900) / 100 + ((v.year - 1) - 1600) / 400
	ydays: u64
	switch v.mon {
	case 1:
		ydays = 0
	case 2:
		ydays = 31
	case 3:
		ydays = 59
	case 4:
		ydays = 90
	case 5:
		ydays = 120
	case 6:
		ydays = 151
	case 7:
		ydays = 181
	case 8:
		ydays = 212
	case 9:
		ydays = 243
	case 10:
		ydays = 273
	case 11:
		ydays = 304
	case 12:
		ydays = 334
	case:
		return 0, false
	}
	ydays = ydays + u64(v.day) - 1
	if is_leap_year(v.year) && v.mon > 2 {
		ydays += 1
	}
	days := (u64(v.year) - 1970) * 365 + u64(leap_years) + ydays
	secs := u64(v.sec) + u64(v.min) * 60 + u64(v.hour) * 3600 + days * 86400
	if secs > u64(max(i64)) {
		return 0, false
	}
	return secs, true
}

// Parses an IMF-fixdate, else an RFC 850 date, else an asctime date, from `s`
// without its leading and trailing whitespace, and checks that the date exists
// and falls on its weekday.
http_date_from_str :: proc(s: string) -> (date: Http_Date, err: Error) {
	if !is_ascii(s) {
		return {}, .Invalid
	}
	x := support.trim(s)
	date, err = parse_imf_fixdate(x)
	if err != nil {
		date, err = parse_rfc850_date(x)
	}
	if err != nil {
		date, err = parse_asctime(x)
	}
	if err != nil {
		return {}, err
	}
	if !http_date_is_valid(date) {
		return {}, .Invalid
	}
	return date, nil
}

@(private = "file")
is_ascii :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] >= 0x80 {
			return false
		}
	}
	return true
}

@(private = "file")
toint_1 :: proc(x: u8) -> (v: u8, err: Error) {
	result := x - '0'
	if result < 10 {
		return result, nil
	}
	return 0, .Invalid
}

@(private = "file")
toint_2 :: proc(s: string) -> (v: u8, err: Error) {
	high := s[0] - '0'
	low := s[1] - '0'

	if high < 10 && low < 10 {
		return high * 10 + low, nil
	}
	return 0, .Invalid
}

@(private = "file")
toint_4 :: proc(s: string) -> (v: u16, err: Error) {
	a := u16(s[0] - '0')
	b := u16(s[1] - '0')
	c := u16(s[2] - '0')
	d := u16(s[3] - '0')

	if a < 10 && b < 10 && c < 10 && d < 10 {
		return a * 1000 + b * 100 + c * 10 + d, nil
	}
	return 0, .Invalid
}

@(private = "file")
parse_imf_fixdate :: proc(s: string) -> (date: Http_Date, err: Error) {
	// Example: `Sun, 06 Nov 1994 08:49:37 GMT`
	if len(s) != 29 || s[25:] != " GMT" || s[16] != ' ' || s[19] != ':' || s[22] != ':' {
		return {}, .Invalid
	}
	sec := toint_2(s[23:25]) or_return
	min_ := toint_2(s[20:22]) or_return
	hour := toint_2(s[17:19]) or_return
	day := toint_2(s[5:7]) or_return
	mon: u8
	switch s[7:12] {
	case " Jan ":
		mon = 1
	case " Feb ":
		mon = 2
	case " Mar ":
		mon = 3
	case " Apr ":
		mon = 4
	case " May ":
		mon = 5
	case " Jun ":
		mon = 6
	case " Jul ":
		mon = 7
	case " Aug ":
		mon = 8
	case " Sep ":
		mon = 9
	case " Oct ":
		mon = 10
	case " Nov ":
		mon = 11
	case " Dec ":
		mon = 12
	case:
		return {}, .Invalid
	}
	year := toint_4(s[12:16]) or_return
	wday: u8
	switch s[:5] {
	case "Mon, ":
		wday = 1
	case "Tue, ":
		wday = 2
	case "Wed, ":
		wday = 3
	case "Thu, ":
		wday = 4
	case "Fri, ":
		wday = 5
	case "Sat, ":
		wday = 6
	case "Sun, ":
		wday = 7
	case:
		return {}, .Invalid
	}
	return {sec = sec, min = min_, hour = hour, day = day, mon = mon, year = year, wday = wday}, nil
}

@(private = "file")
parse_rfc850_date :: proc(s: string) -> (date: Http_Date, err: Error) {
	// Example: `Sunday, 06-Nov-94 08:49:37 GMT`
	if len(s) < 23 {
		return {}, .Invalid
	}

	weekdays := [7]string{"Monday, ", "Tuesday, ", "Wednesday, ", "Thursday, ", "Friday, ", "Saturday, ", "Sunday, "}
	s := s
	wday: u8
	for name, i in weekdays {
		if strings.has_prefix(s, name) {
			s, wday = s[len(name):], u8(i + 1)
			break
		}
	}
	if wday == 0 {
		return {}, .Invalid
	}
	if len(s) != 22 || s[9] != ' ' || s[12] != ':' || s[15] != ':' || s[18:22] != " GMT" {
		return {}, .Invalid
	}
	year := u16(toint_2(s[7:9]) or_return)
	if year < 70 {
		year += 2000
	} else {
		year += 1900
	}
	sec := toint_2(s[16:18]) or_return
	min_ := toint_2(s[13:15]) or_return
	hour := toint_2(s[10:12]) or_return
	day := toint_2(s[0:2]) or_return
	mon: u8
	switch s[2:7] {
	case "-Jan-":
		mon = 1
	case "-Feb-":
		mon = 2
	case "-Mar-":
		mon = 3
	case "-Apr-":
		mon = 4
	case "-May-":
		mon = 5
	case "-Jun-":
		mon = 6
	case "-Jul-":
		mon = 7
	case "-Aug-":
		mon = 8
	case "-Sep-":
		mon = 9
	case "-Oct-":
		mon = 10
	case "-Nov-":
		mon = 11
	case "-Dec-":
		mon = 12
	case:
		return {}, .Invalid
	}
	return {sec = sec, min = min_, hour = hour, day = day, mon = mon, year = year, wday = wday}, nil
}

@(private = "file")
parse_asctime :: proc(s: string) -> (date: Http_Date, err: Error) {
	// Example: `Sun Nov  6 08:49:37 1994`
	if len(s) != 24 || s[10] != ' ' || s[13] != ':' || s[16] != ':' || s[19] != ' ' {
		return {}, .Invalid
	}
	sec := toint_2(s[17:19]) or_return
	min_ := toint_2(s[14:16]) or_return
	hour := toint_2(s[11:13]) or_return
	day: u8
	{
		x := s[8:10]
		if x[0] == ' ' {
			day = toint_1(x[1]) or_return
		} else {
			day = toint_2(x) or_return
		}
	}
	mon: u8
	switch s[4:8] {
	case "Jan ":
		mon = 1
	case "Feb ":
		mon = 2
	case "Mar ":
		mon = 3
	case "Apr ":
		mon = 4
	case "May ":
		mon = 5
	case "Jun ":
		mon = 6
	case "Jul ":
		mon = 7
	case "Aug ":
		mon = 8
	case "Sep ":
		mon = 9
	case "Oct ":
		mon = 10
	case "Nov ":
		mon = 11
	case "Dec ":
		mon = 12
	case:
		return {}, .Invalid
	}
	year := toint_4(s[20:24]) or_return
	wday: u8
	switch s[0:4] {
	case "Mon ":
		wday = 1
	case "Tue ":
		wday = 2
	case "Wed ":
		wday = 3
	case "Thu ":
		wday = 4
	case "Fri ":
		wday = 5
	case "Sat ":
		wday = 6
	case "Sun ":
		wday = 7
	case:
		return {}, .Invalid
	}
	return {sec = sec, min = min_, hour = hour, day = day, mon = mon, year = year, wday = wday}, nil
}

@(private = "file")
is_leap_year :: proc(y: u16) -> bool {
	return y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
}
