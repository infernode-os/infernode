implement Spoken;

#
# Text as it is to be said (module/spoken.m).
#

include "spoken.m";

months := array[] of {
	"January", "February", "March", "April", "May", "June", "July",
	"August", "September", "October", "November", "December",
};

spoken(text: string): string
{
	return words(lines(text));
}

# Markdown's marks at the start of a line and across lines: a heading's
# #, a list's - or *, a quote's >, a table's bars and rule; each line of
# several ends as a sentence does.
lines(text: string): string
{
	out := "";
	i := 0;
	n := len text;
	while(i < n){
		j := i;
		while(j < n && text[j] != '\n')
			j++;
		l := line(text[i:j]);
		i = j + 1;
		if(l == "")
			continue;
		if(out != ""){
			c := out[len out - 1];
			if(c != '.' && c != '!' && c != '?' && c != ':' && c != ';' && c != ',')
				out += ".";
			out += " ";
		}
		out += l;
	}
	return out;
}

line(l: string): string
{
	# what begins it
	i := 0;
	while(i < len l && (l[i] == ' ' || l[i] == '\t'))
		i++;
	if(i < len l && l[i] == '#'){
		while(i < len l && l[i] == '#')
			i++;
	}else if(i + 1 < len l && (l[i] == '-' || l[i] == '*' || l[i] == '>' || l[i] == 16r2022) && l[i+1] == ' ')
		i++;
	while(i < len l && (l[i] == ' ' || l[i] == '\t'))
		i++;
	l = l[i:];
	# a table's rule, or a line of marks alone
	for(i = 0; i < len l; i++)
		if(l[i] != '-' && l[i] != '|' && l[i] != ':' && l[i] != ' ' && l[i] != '=' && l[i] != '*' && l[i] != '_')
			break;
	if(i == len l)
		return "";
	out := "";
	for(i = 0; i < len l; i++){
		c := l[i];
		case c {
		'`' =>
			;
		'*' or '_' or '~' =>
			# emphasis is doubled, or opens or closes a word
			dbl := i + 1 < len l && l[i+1] == c;
			edge := i == 0 || l[i-1] == ' ' || i + 1 == len l || l[i+1] == ' ' || punct(l[i+1]);
			if(dbl)
				i++;
			else if(!(edge && c != '~') || (i > 0 && l[i-1] == ' ' && i + 1 < len l && l[i+1] == ' '))
				out[len out] = c;
		'|' =>
			# a table's row: its cells, with commas between
			while(len out > 0 && out[len out - 1] == ' ')
				out = out[0:len out - 1];
			if(out != "" && i + 1 < len l && rest(l[i+1:]))
				out += ", ";
			while(i + 1 < len l && l[i+1] == ' ')
				i++;
		'[' =>
			# [text](address): the text
			(t, k) := link(l, i);
			if(k > i){
				out += t;
				i = k;
			}else
				out[len out] = c;
		* =>
			out[len out] = c;
		}
	}
	while(len out > 0 && (out[len out - 1] == ' ' || out[len out - 1] == '\t'))
		out = out[0:len out - 1];
	return out;
}

punct(c: int): int
{
	return c == '.' || c == ',' || c == ':' || c == ';' || c == '!' || c == '?' || c == ')';
}

# whether anything but space is left
rest(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] != ' ' && s[i] != '\t' && s[i] != '|')
			return 1;
	return 0;
}

# l[i] is '[': the text of [text](address) and the index of its ')', or i
link(l: string, i: int): (string, int)
{
	for(j := i + 1; j < len l && l[j] != ']'; j++)
		if(l[j] == '[')
			return (nil, i);
	if(j + 1 >= len l || l[j+1] != '(')
		return (nil, i);
	for(k := j + 2; k < len l && l[k] != ')'; k++)
		if(l[k] == ' ')
			return (nil, i);
	if(k >= len l)
		return (nil, i);
	return (l[i+1:j], k);
}

digit(c: int): int
{
	return c >= '0' && c <= '9';
}

# the digits at s[i:], at most max of them: their value and how many
num(s: string, i, max: int): (int, int)
{
	v := 0;
	for(n := 0; n < max && i + n < len s && digit(s[i+n]); n++)
		v = v*10 + s[i+n] - '0';
	return (v, n);
}

ordinal(d: int): string
{
	suf := "th";
	if(d % 100 < 11 || d % 100 > 13)
		case d % 10 {
		1 => suf = "st";
		2 => suf = "nd";
		3 => suf = "rd";
		}
	return string d + suf;
}

# What is written within a line: a date, money, degrees, an address.
words(s: string): string
{
	out := "";
	n := len s;
	for(i := 0; i < n; i++){
		c := s[i];
		before := i == 0 || !(digit(s[i-1]) || s[i-1] == '-' || s[i-1] == '.' || s[i-1] == '/');
		# 2026-12-11
		if(digit(c) && before && i + 10 <= n && s[i+4] == '-' && s[i+7] == '-'){
			(y, ny) := num(s, i, 4);
			(m, nm) := num(s, i+5, 2);
			(d, nd) := num(s, i+8, 2);
			after := i + 10 == n || !(digit(s[i+10]) || s[i+10] == '-');
			if(ny == 4 && nm == 2 && nd == 2 && m >= 1 && m <= 12 && d >= 1 && d <= 31 && after){
				out += "the " + ordinal(d) + " of " + months[m-1] + " " + string y;
				i += 9;
				# 2026-12-11T14:30
				if(i + 2 < n && s[i+1] == 'T' && digit(s[i+2])){
					out += " at ";
					i++;
				}
				continue;
			}
		}
		# £5.50
		unit := "";
		case c {
		16rA3 =>	unit = "pound";
		'$' =>	unit = "dollar";
		16r20AC =>	unit = "euro";
		}
		if(unit != "" && i + 1 < n && digit(s[i+1])){
			j := i + 1;
			whole := "";
			while(j < n && (digit(s[j]) || (s[j] == ',' && j + 1 < n && digit(s[j+1])))){
				if(s[j] != ',')
					whole[len whole] = s[j];
				j++;
			}
			if(j + 2 < n + 0 && s[j] == '.' && digit(s[j+1]) && j + 2 < n && digit(s[j+2]) && (j + 3 == n || !digit(s[j+3]))){
				(p, nil) := num(s, j+1, 2);
				out += whole + " " + unit;
				if(whole != "1")
					out += "s";
				# 5 pounds 50, as it is said; under ten, "and 5 pence"
				if(p >= 10)
					out += " " + string p;
				else if(p != 0){
					small := "cent";
					if(unit == "pound")
						small = "pence";
					if(p == 1 && unit == "pound")
						small = "penny";
					else if(p != 1 && unit != "pound")
						small += "s";
					out += " and " + string p + " " + small;
				}
				i = j + 2;
				continue;
			}
		}
		# 21°C
		if(c == 16rB0){
			out += " degrees";
			if(i + 1 < n && (s[i+1] == 'C' || s[i+1] == 'F') && (i + 2 == n || !letter(s[i+2]))){
				if(s[i+1] == 'C')
					out += " Celsius";
				else
					out += " Fahrenheit";
				i++;
			}
			continue;
		}
		# https://www.example.com/a/b?c: the site's name
		if(c == 'h' && (i == 0 || !letter(s[i-1]))){
			k := 0;
			if(i + 8 <= n && s[i:i+8] == "https://")
				k = 8;
			else if(i + 7 <= n && s[i:i+7] == "http://")
				k = 7;
			if(k > 0){
				j := i + k;
				if(j + 4 <= n && s[j:j+4] == "www.")
					j += 4;
				h := j;
				while(j < n && s[j] != '/' && s[j] != ' ' && s[j] != ')' && s[j] != '?' && s[j] != '#' && s[j] != ',')
					j++;
				e := j;
				while(j < n && s[j] != ' ' && s[j] != ')' && s[j] != ',')
					j++;
				# a full stop that ended the sentence is the sentence's
				bare := j == e;
				if(bare)
					while(e > h && s[e-1] == '.')
						e--;
				else
					while(j > e && (s[j-1] == '.' || s[j-1] == '!' || s[j-1] == '?'))
						j--;
				if(e > h){
					out += s[h:e];
					if(bare)
						i = e - 1;
					else
						i = j - 1;
					continue;
				}
			}
		}
		out[len out] = c;
	}
	return out;
}

letter(c: int): int
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
}
