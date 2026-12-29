package mln_third_party_skrifa

// The script and style classes of FreeType's autofitter (`afscript.h` and
// `afstyles.h`) and the codepoint ranges they cover.
//
// Transcribed from the file skrifa ships, which its
// scripts/gen_autohint_styles.py writes and `outline/autohint/style.rs`
// includes. `testdata/autohint-style-06/classes.txt` holds the tables as the
// crate has them.

import font_types "mln:third_party/font_types"

#assert(len(style_classes) == MAX_STYLES)

// Indices into `script_classes`.

SCRIPT_CLASS_ADLM :: 0
SCRIPT_CLASS_ARAB :: 1
SCRIPT_CLASS_ARMN :: 2
SCRIPT_CLASS_AVST :: 3
SCRIPT_CLASS_BAMU :: 4
SCRIPT_CLASS_BENG :: 5
SCRIPT_CLASS_BUHD :: 6
SCRIPT_CLASS_CAKM :: 7
SCRIPT_CLASS_CANS :: 8
SCRIPT_CLASS_CARI :: 9
SCRIPT_CLASS_CHER :: 10
SCRIPT_CLASS_COPT :: 11
SCRIPT_CLASS_CPRT :: 12
SCRIPT_CLASS_CYRL :: 13
SCRIPT_CLASS_DEVA :: 14
SCRIPT_CLASS_DSRT :: 15
SCRIPT_CLASS_ETHI :: 16
SCRIPT_CLASS_GEOR :: 17
SCRIPT_CLASS_GEOK :: 18
SCRIPT_CLASS_GLAG :: 19
SCRIPT_CLASS_GOTH :: 20
SCRIPT_CLASS_GREK :: 21
SCRIPT_CLASS_GUJR :: 22
SCRIPT_CLASS_GURU :: 23
SCRIPT_CLASS_HEBR :: 24
SCRIPT_CLASS_HMNP :: 25
SCRIPT_CLASS_KALI :: 26
SCRIPT_CLASS_KHMR :: 27
SCRIPT_CLASS_KHMS :: 28
SCRIPT_CLASS_KNDA :: 29
SCRIPT_CLASS_LAOO :: 30
SCRIPT_CLASS_LATN :: 31
SCRIPT_CLASS_LATB :: 32
SCRIPT_CLASS_LATP :: 33
SCRIPT_CLASS_LISU :: 34
SCRIPT_CLASS_MLYM :: 35
SCRIPT_CLASS_MEDF :: 36
SCRIPT_CLASS_MONG :: 37
SCRIPT_CLASS_MYMR :: 38
SCRIPT_CLASS_NKOO :: 39
SCRIPT_CLASS_NONE :: 40
SCRIPT_CLASS_OLCK :: 41
SCRIPT_CLASS_ORKH :: 42
SCRIPT_CLASS_OSGE :: 43
SCRIPT_CLASS_OSMA :: 44
SCRIPT_CLASS_ROHG :: 45
SCRIPT_CLASS_SAUR :: 46
SCRIPT_CLASS_SHAW :: 47
SCRIPT_CLASS_SINH :: 48
SCRIPT_CLASS_SUND :: 49
SCRIPT_CLASS_TAML :: 50
SCRIPT_CLASS_TAVT :: 51
SCRIPT_CLASS_TELU :: 52
SCRIPT_CLASS_TFNG :: 53
SCRIPT_CLASS_THAI :: 54
SCRIPT_CLASS_VAII :: 55
SCRIPT_CLASS_LIMB :: 56
SCRIPT_CLASS_ORYA :: 57
SCRIPT_CLASS_SYLO :: 58
SCRIPT_CLASS_TIBT :: 59
SCRIPT_CLASS_HANI :: 60

// Indices into `style_classes`.

STYLE_CLASS_ADLM :: 0
STYLE_CLASS_ARAB :: 1
STYLE_CLASS_ARMN :: 2
STYLE_CLASS_AVST :: 3
STYLE_CLASS_BAMU :: 4
STYLE_CLASS_BENG :: 5
STYLE_CLASS_BUHD :: 6
STYLE_CLASS_CAKM :: 7
STYLE_CLASS_CANS :: 8
STYLE_CLASS_CARI :: 9
STYLE_CLASS_CHER :: 10
STYLE_CLASS_COPT :: 11
STYLE_CLASS_CPRT :: 12
STYLE_CLASS_CYRL_C2CP :: 13
STYLE_CLASS_CYRL_C2SC :: 14
STYLE_CLASS_CYRL_ORDN :: 15
STYLE_CLASS_CYRL_PCAP :: 16
STYLE_CLASS_CYRL_RUBY :: 17
STYLE_CLASS_CYRL_SINF :: 18
STYLE_CLASS_CYRL_SMCP :: 19
STYLE_CLASS_CYRL_SUBS :: 20
STYLE_CLASS_CYRL_SUPS :: 21
STYLE_CLASS_CYRL_TITL :: 22
STYLE_CLASS_CYRL :: 23
STYLE_CLASS_DEVA :: 24
STYLE_CLASS_DSRT :: 25
STYLE_CLASS_ETHI :: 26
STYLE_CLASS_GEOR :: 27
STYLE_CLASS_GEOK :: 28
STYLE_CLASS_GLAG :: 29
STYLE_CLASS_GOTH :: 30
STYLE_CLASS_GREK_C2CP :: 31
STYLE_CLASS_GREK_C2SC :: 32
STYLE_CLASS_GREK_ORDN :: 33
STYLE_CLASS_GREK_PCAP :: 34
STYLE_CLASS_GREK_RUBY :: 35
STYLE_CLASS_GREK_SINF :: 36
STYLE_CLASS_GREK_SMCP :: 37
STYLE_CLASS_GREK_SUBS :: 38
STYLE_CLASS_GREK_SUPS :: 39
STYLE_CLASS_GREK_TITL :: 40
STYLE_CLASS_GREK :: 41
STYLE_CLASS_GUJR :: 42
STYLE_CLASS_GURU :: 43
STYLE_CLASS_HEBR :: 44
STYLE_CLASS_HMNP :: 45
STYLE_CLASS_KALI :: 46
STYLE_CLASS_KHMR :: 47
STYLE_CLASS_KHMS :: 48
STYLE_CLASS_KNDA :: 49
STYLE_CLASS_LAOO :: 50
STYLE_CLASS_LATN_C2CP :: 51
STYLE_CLASS_LATN_C2SC :: 52
STYLE_CLASS_LATN_ORDN :: 53
STYLE_CLASS_LATN_PCAP :: 54
STYLE_CLASS_LATN_RUBY :: 55
STYLE_CLASS_LATN_SINF :: 56
STYLE_CLASS_LATN_SMCP :: 57
STYLE_CLASS_LATN_SUBS :: 58
STYLE_CLASS_LATN_SUPS :: 59
STYLE_CLASS_LATN_TITL :: 60
STYLE_CLASS_LATN :: 61
STYLE_CLASS_LATB :: 62
STYLE_CLASS_LATP :: 63
STYLE_CLASS_LISU :: 64
STYLE_CLASS_MLYM :: 65
STYLE_CLASS_MEDF :: 66
STYLE_CLASS_MONG :: 67
STYLE_CLASS_MYMR :: 68
STYLE_CLASS_NKOO :: 69
STYLE_CLASS_NONE :: 70
STYLE_CLASS_OLCK :: 71
STYLE_CLASS_ORKH :: 72
STYLE_CLASS_OSGE :: 73
STYLE_CLASS_OSMA :: 74
STYLE_CLASS_ROHG :: 75
STYLE_CLASS_SAUR :: 76
STYLE_CLASS_SHAW :: 77
STYLE_CLASS_SINH :: 78
STYLE_CLASS_SUND :: 79
STYLE_CLASS_TAML :: 80
STYLE_CLASS_TAVT :: 81
STYLE_CLASS_TELU :: 82
STYLE_CLASS_TFNG :: 83
STYLE_CLASS_THAI :: 84
STYLE_CLASS_VAII :: 85
STYLE_CLASS_LIMB :: 86
STYLE_CLASS_ORYA :: 87
STYLE_CLASS_SYLO :: 88
STYLE_CLASS_TIBT :: 89
STYLE_CLASS_HANI :: 90

// Every script class. The indices are the `SCRIPT_CLASS_*` constants.
@(rodata)
script_classes := [?]Script_Class {
	{
		name = "Adlam",
		group = .Default,
		tag = {'A', 'd', 'l', 'm'},
		std_chars = "𞤌 𞤮",
		blues = {
			{"𞤌 𞤅 𞤈 𞤏 𞤔 𞤚", {.Top}},
			{"𞤂 𞤖", {}},
			{"𞤬 𞤮 𞤻 𞤼 𞤾", {.Top, .X_Height}},
			{"𞤤 𞤨 𞤩 𞤭 𞤴 𞤸 𞤺 𞥀", {}},
		},
	},
	{
		name = "Arabic",
		group = .Default,
		tag = {'A', 'r', 'a', 'b'},
		std_chars = "ل ح ـ",
		blues = {{"ا إ ل ك ط ظ", {.Top}}, {"ت ث ط ظ ك", {}}, {"ـ", {.Neutral}}},
	},
	{
		name = "Armenian",
		group = .Default,
		tag = {'A', 'r', 'm', 'n'},
		std_chars = "ս Ս",
		blues = {
			{"Ա Մ Ւ Ս Բ Գ Դ Օ", {.Top}},
			{"Ւ Ո Դ Ճ Շ Ս Տ Օ", {}},
			{"ե է ի մ վ ֆ ճ", {.Top}},
			{"ա յ ւ ս գ շ ր օ", {.Top, .X_Height}},
			{"հ ո ճ ա ե ծ ս օ", {}},
			{"բ ը ի լ ղ պ փ ց", {}},
		},
	},
	{
		name = "Avestan",
		group = .Default,
		tag = {'A', 'v', 's', 't'},
		std_chars = "𐬚",
		blues = {{"𐬀 𐬁 𐬐 𐬛", {.Top}}, {"𐬀 𐬁", {}}},
	},
	{
		name = "Bamum",
		group = .Default,
		tag = {'B', 'a', 'm', 'u'},
		std_chars = "ꛁ ꛯ",
		blues = {{"ꚧ ꚨ ꛛ ꛉ ꛁ ꛈ ꛫ ꛯ", {.Top}}, {"ꚭ ꚳ ꚶ ꛬ ꚢ ꚽ ꛯ ꛲", {}}},
	},
	{
		name = "Bengali",
		group = .Default,
		tag = {'B', 'e', 'n', 'g'},
		hint_top_to_bottom = true,
		std_chars = "০ ৪",
		blues = {
			{"ই ট ঠ ি ী ৈ ৗ", {.Top}},
			{"ও এ ড ত ন ব ল ক", {.Top}},
			{"অ ড ত ন ব ভ ল ক", {.Top, .Neutral, .X_Height}},
			{"অ ড ত ন ব ভ ল ক", {}},
		},
	},
	{
		name = "Buhid",
		group = .Default,
		tag = {'B', 'u', 'h', 'd'},
		std_chars = "ᝋ ᝏ",
		blues = {
			{"ᝐ ᝈ", {.Top}},
			{"ᝅ ᝊ ᝎ", {.Top}},
			{"ᝂ ᝃ ᝉ ᝌ", {.Top, .X_Height}},
			{"ᝀ ᝃ ᝆ ᝉ ᝋ ᝏ ᝑ", {}},
		},
	},
	{
		name = "Chakma",
		group = .Default,
		tag = {'C', 'a', 'k', 'm'},
		std_chars = "𑄤 𑄉 𑄛",
		blues = {
			{"𑄃 𑄅 𑄉 𑄙 𑄗", {.Top}},
			{"𑄅 𑄛 𑄝 𑄗 𑄓", {}},
			{"𑄖𑄳𑄢 𑄘𑄳𑄢 𑄙𑄳𑄢 𑄤𑄳𑄢 𑄥𑄳𑄢", {}},
		},
	},
	{
		name = "Canadian Syllabics",
		group = .Default,
		tag = {'C', 'a', 'n', 's'},
		std_chars = "ᑌ ᓚ",
		blues = {
			{"ᗜ ᖴ ᐁ ᒣ ᑫ ᑎ ᔑ ᗰ", {.Top}},
			{"ᗶ ᖵ ᒧ ᐃ ᑌ ᒍ ᔑ ᗢ", {}},
			{"ᓓ ᓕ ᓀ ᓂ ᓄ ᕄ ᕆ ᘣ", {.Top, .X_Height}},
			{"ᕃ ᓂ ᓀ ᕂ ᓗ ᓚ ᕆ ᘣ", {}},
			{"ᐪ ᙆ ᣘ ᐢ ᒾ ᣗ ᔆ", {.Top}},
			{"ᙆ ᗮ ᒻ ᐞ ᔆ ᒡ ᒢ ᓑ", {}},
		},
	},
	{
		name = "Carian",
		group = .Default,
		tag = {'C', 'a', 'r', 'i'},
		std_chars = "𐊫 𐋉",
		blues = {{"𐊧 𐊫 𐊬 𐊭 𐊱 𐊺 𐊼 𐊿", {.Top}}, {"𐊣 𐊧 𐊷 𐋀 𐊫 𐊸 𐋉", {}}},
	},
	{
		name = "Cherokee",
		group = .Default,
		tag = {'C', 'h', 'e', 'r'},
		std_chars = "Ꭴ Ꮕ ꮕ",
		blues = {
			{"Ꮖ Ꮋ Ꭼ Ꮓ Ꭴ Ꮳ Ꭶ Ꮥ", {.Top}},
			{"Ꮖ Ꮋ Ꭼ Ꮓ Ꭴ Ꮳ Ꭶ Ꮥ", {}},
			{"ꮒ ꮤ ꮶ ꭴ ꭾ ꮗ ꮝ ꮿ", {.Top}},
			{"ꮖ ꭼ ꮓ ꮠ ꮳ ꭶ ꮥ ꮻ", {.Top, .X_Height}},
			{"ꮖ ꭼ ꮓ ꮠ ꮳ ꭶ ꮥ ꮻ", {}},
			{"ᏸ ꮐ ꭹ ꭻ", {}},
		},
	},
	{
		name = "Coptic",
		group = .Default,
		tag = {'C', 'o', 'p', 't'},
		std_chars = "Ⲟ ⲟ",
		blues = {
			{"Ⲍ Ⲏ Ⲡ Ⳟ Ⲟ Ⲑ Ⲥ Ⳋ", {.Top}},
			{"Ⳑ Ⳙ Ⳟ Ⲏ Ⲟ Ⲑ Ⳝ Ⲱ", {}},
			{"ⲍ ⲏ ⲡ ⳟ ⲟ ⲑ ⲥ ⳋ", {.Top, .X_Height}},
			{"ⳑ ⳙ ⳟ ⲏ ⲟ ⲑ ⳝ Ⳓ", {}},
		},
	},
	{
		name = "Cypriot",
		group = .Default,
		tag = {'C', 'p', 'r', 't'},
		std_chars = "𐠅 𐠣",
		blues = {
			{"𐠍 𐠙 𐠳 𐠱 𐠅 𐠓 𐠣 𐠦", {.Top}},
			{"𐠃 𐠊 𐠛 𐠣 𐠳 𐠵 𐠐", {}},
			{"𐠈 𐠏 𐠖", {.Top}},
			{"𐠈 𐠏 𐠖", {}},
		},
	},
	{
		name = "Cyrillic",
		group = .Default,
		tag = {'C', 'y', 'r', 'l'},
		std_chars = "о О",
		blues = {
			{"Б В Е П З О С Э", {.Top}},
			{"Б В Е Ш З О С Э", {}},
			{"х п н ш е з о с", {.Top, .X_Height}},
			{"х п н ш е з о с", {}},
			{"р у ф", {}},
		},
	},
	{
		name = "Devanagari",
		group = .Default,
		tag = {'D', 'e', 'v', 'a'},
		hint_top_to_bottom = true,
		std_chars = "ठ व ट",
		blues = {
			{"ई ऐ ओ औ ि ी ो ौ", {.Top}},
			{"क म अ आ थ ध भ श", {.Top}},
			{"क न म उ छ ट ठ ड", {.Top, .Neutral, .X_Height}},
			{"क न म उ छ ट ठ ड", {}},
			{"ु ृ", {}},
		},
	},
	{
		name = "Deseret",
		group = .Default,
		tag = {'D', 's', 'r', 't'},
		std_chars = "𐐄 𐐬",
		blues = {
			{"𐐂 𐐄 𐐋 𐐗 𐐑", {.Top}},
			{"𐐀 𐐂 𐐄 𐐗 𐐛", {}},
			{"𐐪 𐐬 𐐳 𐐿 𐐹", {.Top, .X_Height}},
			{"𐐨 𐐪 𐐬 𐐿 𐑃", {}},
		},
	},
	{
		name = "Ethiopic",
		group = .Default,
		tag = {'E', 't', 'h', 'i'},
		std_chars = "ዐ",
		blues = {{"ሀ ሃ ዘ ፐ ማ በ ዋ ዐ", {.Top}}, {"ለ ሐ በ ዘ ሀ ሪ ዐ ጨ", {}}},
	},
	{
		name = "Georgian (Mkhedruli)",
		group = .Default,
		tag = {'G', 'e', 'o', 'r'},
		std_chars = "ი ე ა Ჿ",
		blues = {
			{"გ დ ე ვ თ ი ო ღ", {.Top, .X_Height}},
			{"ა ზ მ ს შ ძ ხ პ", {}},
			{"ს ხ ქ ზ მ შ ჩ წ", {.Top}},
			{"ე ვ ჟ ტ უ ფ ქ ყ", {}},
			{"Ნ Ჟ Ჳ Ჸ Გ Ე Ო Ჴ", {.Top}},
			{"Ი Ჲ Ო Ჩ Მ Შ Ჯ Ჽ", {}},
		},
	},
	{
		name = "Georgian (Khutsuri)",
		group = .Default,
		tag = {'G', 'e', 'o', 'k'},
		std_chars = "Ⴖ Ⴑ ⴙ",
		blues = {
			{"Ⴑ Ⴇ Ⴙ Ⴜ Ⴄ Ⴅ Ⴓ Ⴚ", {.Top}},
			{"Ⴄ Ⴅ Ⴇ Ⴈ Ⴆ Ⴑ Ⴊ Ⴋ", {}},
			{"ⴁ ⴗ ⴂ ⴄ ⴅ ⴇ ⴔ ⴖ", {.Top, .X_Height}},
			{"ⴈ ⴌ ⴖ ⴎ ⴃ ⴆ ⴋ ⴢ", {}},
			{"ⴐ ⴑ ⴓ ⴕ ⴙ ⴛ ⴡ ⴣ", {.Top}},
			{"ⴄ ⴅ ⴔ ⴕ ⴁ ⴂ ⴘ ⴝ", {}},
		},
	},
	{
		name = "Glagolitic",
		group = .Default,
		tag = {'G', 'l', 'a', 'g'},
		std_chars = "Ⱅ ⱅ",
		blues = {
			{"Ⰵ Ⱄ Ⱚ Ⰴ Ⰲ Ⰺ Ⱛ Ⰻ", {.Top}},
			{"Ⰵ Ⰴ Ⰲ Ⱚ Ⱎ Ⱑ Ⰺ Ⱄ", {}},
			{"ⰵ ⱄ ⱚ ⰴ ⰲ ⰺ ⱛ ⰻ", {.Top, .X_Height}},
			{"ⰵ ⰴ ⰲ ⱚ ⱎ ⱑ ⰺ ⱄ", {}},
		},
	},
	{
		name = "Gothic",
		group = .Default,
		tag = {'G', 'o', 't', 'h'},
		hint_top_to_bottom = true,
		std_chars = "𐌴 𐌾 𐍃",
		blues = {{"𐌲 𐌶 𐍀 𐍄 𐌴 𐍃 𐍈 𐌾", {.Top}}, {"𐌶 𐌴 𐍃 𐍈", {}}},
	},
	{
		name = "Greek",
		group = .Default,
		tag = {'G', 'r', 'e', 'k'},
		std_chars = "ο Ο",
		blues = {
			{"Γ Β Ε Ζ Θ Ο Ω", {.Top}},
			{"Β Δ Ζ Ξ Θ Ο", {}},
			{"β θ δ ζ λ ξ", {.Top}},
			{"α ε ι ο π σ τ ω", {.Top, .X_Height}},
			{"α ε ι ο π σ τ ω", {}},
			{"β γ η μ ρ φ χ ψ", {}},
		},
	},
	{
		name = "Gujarati",
		group = .Default,
		tag = {'G', 'u', 'j', 'r'},
		std_chars = "ટ ૦",
		blues = {
			{"ત ન ઋ ઌ છ ટ ર ૦", {.Top, .X_Height}},
			{"ખ ગ ઘ ઞ ઇ ઈ ઠ જ", {}},
			{"ઈ ઊ િ ી લી શ્ચિ જિ સી", {.Top}},
			{"ુ ૃ ૄ ખુ છૃ છૄ", {}},
			{"૦ ૧ ૨ ૩ ૭", {.Top}},
		},
	},
	{
		name = "Gurmukhi",
		group = .Default,
		tag = {'G', 'u', 'r', 'u'},
		hint_top_to_bottom = true,
		std_chars = "ਠ ਰ ੦",
		blues = {
			{"ਇ ਈ ਉ ਏ ਓ ੳ ਿ ੀ", {.Top}},
			{"ਕ ਗ ਙ ਚ ਜ ਤ ਧ ਸ", {.Top}},
			{"ਕ ਗ ਙ ਚ ਜ ਤ ਧ ਸ", {.Top, .Neutral, .X_Height}},
			{"ਅ ਏ ਓ ਗ ਜ ਠ ਰ ਸ", {}},
			{"੦ ੧ ੨ ੩ ੭", {.Top}},
		},
	},
	{
		name = "Hebrew",
		group = .Default,
		tag = {'H', 'e', 'b', 'r'},
		std_chars = "ם",
		blues = {{"ב ד ה ח ך כ ם ס", {.Top, .Long}}, {"ב ט כ ם ס צ", {}}, {"ק ך ן ף ץ", {}}},
	},
	{
		name = "Nyiakeng Puachue Hmong",
		group = .Default,
		tag = {'H', 'm', 'n', 'p'},
		std_chars = "𞄨",
		blues = {{"𞄀 𞄁 𞄈 𞄑 𞄧 𞄬", {.Top}}, {"𞄁 𞄜 𞄠 𞄡 𞄤 𞅂", {}}},
	},
	{
		name = "Kayah Li",
		group = .Default,
		tag = {'K', 'a', 'l', 'i'},
		std_chars = "ꤍ ꤀",
		blues = {
			{"꤅ ꤏ ꤁ ꤋ ꤀ ꤍ", {.Top, .X_Height}},
			{"꤈ ꤘ ꤀ ꤍ ꤢ", {}},
			{"ꤖ ꤡ", {.Top}},
			{"ꤑ ꤜ ꤞ", {}},
			{"ꤑ꤬ ꤜ꤭ ꤔ꤬", {}},
		},
	},
	{
		name = "Khmer",
		group = .Default,
		tag = {'K', 'h', 'm', 'r'},
		std_chars = "០",
		blues = {
			{"ខ ទ ន ឧ ឩ ា", {.Top, .X_Height}},
			{"ក្ក ក្ខ ក្គ ក្ថ", {.Sub_Top}},
			{"ខ ឃ ច ឋ ប ម យ ឲ", {}},
			{"ត្រ រៀ ឲ្យ អឿ", {}},
			{"ន្ត្រៃ ង្ខ្យ ក្បៀ ច្រៀ ន្តឿ ល្បឿ", {}},
		},
	},
	{
		name = "Khmer Symbols",
		group = .Default,
		tag = {'K', 'h', 'm', 's'},
		std_chars = "᧡ ᧪",
		blues = {{"᧠ ᧡", {.Top, .X_Height}}, {"᧶ ᧹", {}}},
	},
	{
		name = "Kannada",
		group = .Default,
		tag = {'K', 'n', 'd', 'a'},
		std_chars = "೦ ಬ",
		blues = {{"ಇ ಊ ಐ ಣ ಸಾ ನಾ ದಾ ರಾ", {.Top}}, {"ಅ ಉ ಎ ಲ ೦ ೨ ೬ ೭", {}}},
	},
	{
		name = "Lao",
		group = .Default,
		tag = {'L', 'a', 'o', 'o'},
		std_chars = "໐",
		blues = {
			{"າ ດ ອ ມ ລ ວ ຣ ງ", {.Top, .X_Height}},
			{"າ ອ ບ ຍ ຣ ຮ ວ ຢ", {}},
			{"ປ ຢ ຟ ຝ", {.Top}},
			{"ໂ ໄ ໃ", {.Top}},
			{"ງ ຊ ຖ ຽ ໆ ຯ", {}},
		},
	},
	{
		name = "Latin",
		group = .Default,
		tag = {'L', 'a', 't', 'n'},
		std_chars = "o O 0",
		blues = {
			{"T H E Z O C Q S", {.Top}},
			{"H E Z L O C U S", {}},
			{"f i j k d b h", {.Top}},
			{"u v x z o e s c", {.Top, .X_Height}},
			{"n r x z o e s c", {}},
			{"p q g j y", {}},
		},
	},
	{
		name = "Latin Subscript Fallback",
		group = .Default,
		tag = {'L', 'a', 't', 'b'},
		std_chars = "ₒ ₀",
		blues = {
			{"₀ ₃ ₅ ₇ ₈", {.Top}},
			{"₀ ₁ ₂ ₃ ₈", {}},
			{"ᵢ ⱼ ₕ ₖ ₗ", {.Top}},
			{"ₐ ₑ ₒ ₓ ₙ ₛ ᵥ ᵤ ᵣ", {.Top, .X_Height}},
			{"ₐ ₑ ₒ ₓ ₙ ₛ ᵥ ᵤ ᵣ", {}},
			{"ᵦ ᵧ ᵨ ᵩ ₚ", {}},
		},
	},
	{
		name = "Latin Superscript Fallback",
		group = .Default,
		tag = {'L', 'a', 't', 'p'},
		std_chars = "ᵒ ᴼ ⁰",
		blues = {
			{"⁰ ³ ⁵ ⁷ ᵀ ᴴ ᴱ ᴼ", {.Top}},
			{"⁰ ¹ ² ³ ᴱ ᴸ ᴼ ᵁ", {}},
			{"ᵇ ᵈ ᵏ ʰ ʲ ᶠ ⁱ", {.Top}},
			{"ᵉ ᵒ ʳ ˢ ˣ ᶜ ᶻ", {.Top, .X_Height}},
			{"ᵉ ᵒ ʳ ˢ ˣ ᶜ ᶻ", {}},
			{"ᵖ ʸ ᵍ", {}},
		},
	},
	{
		name = "Lisu",
		group = .Default,
		tag = {'L', 'i', 's', 'u'},
		std_chars = "ꓳ",
		blues = {{"ꓡ ꓧ ꓱ ꓶ ꓩ ꓚ ꓵ ꓳ", {.Top}}, {"ꓕ ꓜ ꓞ ꓡ ꓛ ꓢ ꓳ ꓴ", {}}},
	},
	{
		name = "Malayalam",
		group = .Default,
		tag = {'M', 'l', 'y', 'm'},
		std_chars = "ഠ റ",
		blues = {{"ഒ ട ഠ റ ച പ ച്ച പ്പ", {.Top}}, {"ട ഠ ധ ശ ഘ ച ഥ ല", {}}},
	},
	{
		name = "Medefaidrin",
		group = .Default,
		tag = {'M', 'e', 'd', 'f'},
		std_chars = "𖹡 𖹛 𖹯",
		blues = {
			{"𖹀 𖹁 𖹂 𖹃 𖹏 𖹚 𖹟", {.Top}},
			{"𖹀 𖹁 𖹂 𖹃 𖹏 𖹚 𖹒 𖹓", {}},
			{"𖹤 𖹬 𖹧 𖹴 𖹶 𖹾", {.Top}},
			{"𖹠 𖹡 𖹢 𖹹 𖹳 𖹮", {.Top, .X_Height}},
			{"𖹠 𖹡 𖹢 𖹳 𖹭 𖹽", {}},
			{"𖹥 𖹨 𖹩", {}},
			{"𖺀 𖺅 𖺈 𖺄 𖺍", {.Top}},
		},
	},
	{
		name = "Mongolian",
		group = .Default,
		tag = {'M', 'o', 'n', 'g'},
		hint_top_to_bottom = true,
		std_chars = "ᡂ ᠪ",
		blues = {{"ᠳ ᠴ ᠶ ᠽ ᡂ ᡊ \u200dᡡ\u200d \u200dᡳ\u200d", {.Top}}, {"ᡃ", {}}},
	},
	{
		name = "Myanmar",
		group = .Default,
		tag = {'M', 'y', 'm', 'r'},
		std_chars = "ဝ င ဂ",
		blues = {
			{"ခ ဂ င ဒ ဝ ၥ ၊ ။", {.Top, .X_Height}},
			{"င ဎ ဒ ပ ဗ ဝ ၊ ။", {}},
			{"ဩ ြ ၍ ၏ ၆ ါ ိ", {.Top}},
			{"ဉ ည ဥ ဩ ဨ ၂ ၅ ၉", {}},
		},
	},
	{
		name = "N'Ko",
		group = .Default,
		tag = {'N', 'k', 'o', 'o'},
		std_chars = "ߋ ߀",
		blues = {
			{"ߐ ߉ ߒ ߟ ߖ ߜ ߠ ߥ", {.Top}},
			{"߀ ߘ ߡ ߠ ߥ", {}},
			{"ߏ ߛ ߋ", {.Top, .X_Height}},
			{"ߎ ߏ ߛ ߋ", {}},
		},
	},
	{name = "no script", group = .Default, tag = {'N', 'o', 'n', 'e'}},
	{
		name = "Ol Chiki",
		group = .Default,
		tag = {'O', 'l', 'c', 'k'},
		std_chars = "ᱛ",
		blues = {{"ᱛ ᱜ ᱝ ᱡ ᱢ ᱥ", {.Top}}, {"ᱛ ᱜ ᱝ ᱡ ᱢ ᱥ", {}}},
	},
	{
		name = "Old Turkic",
		group = .Default,
		tag = {'O', 'r', 'k', 'h'},
		std_chars = "𐰗",
		blues = {{"𐰗 𐰘 𐰧", {.Top}}, {"𐰉 𐰗 𐰦 𐰧", {}}},
	},
	{
		name = "Osage",
		group = .Default,
		tag = {'O', 's', 'g', 'e'},
		std_chars = "𐓂 𐓪",
		blues = {
			{"𐒾 𐓍 𐓒 𐓓 𐒻 𐓂 𐒵 𐓆", {.Top}},
			{"𐒰 𐓍 𐓂 𐒿 𐓎 𐒹", {}},
			{"𐒼 𐒽 𐒾", {}},
			{"𐓵 𐓶 𐓺 𐓻 𐓝 𐓣 𐓪 𐓮", {.Top, .X_Height}},
			{"𐓘 𐓚 𐓣 𐓵 𐓡 𐓧 𐓪 𐓶", {}},
			{"𐓤 𐓦 𐓸 𐓹 𐓛", {.Top}},
			{"𐓤 𐓥 𐓦", {}},
		},
	},
	{
		name = "Osmanya",
		group = .Default,
		tag = {'O', 's', 'm', 'a'},
		std_chars = "𐒆 𐒠",
		blues = {{"𐒆 𐒉 𐒐 𐒒 𐒘 𐒛 𐒠 𐒣", {.Top}}, {"𐒀 𐒂 𐒆 𐒈 𐒊 𐒒 𐒠 𐒩", {}}},
	},
	{
		name = "Hanifi Rohingya",
		group = .Default,
		tag = {'R', 'o', 'h', 'g'},
		std_chars = "𐴰",
		blues = {{"𐴃 𐴀 𐴆 𐴖 𐴕", {.Top}}, {"𐴔 𐴖 𐴕 𐴑 𐴐", {}}, {"ـ", {.Neutral}}},
	},
	{
		name = "Saurashtra",
		group = .Default,
		tag = {'S', 'a', 'u', 'r'},
		std_chars = "ꢝ ꣐",
		blues = {{"ꢜ ꢞ ꢳ ꢂ ꢖ ꢒ ꢝ ꢛ", {.Top}}, {"ꢂ ꢨ ꢺ ꢤ ꢎ", {}}},
	},
	{
		name = "Shavian",
		group = .Default,
		tag = {'S', 'h', 'a', 'w'},
		std_chars = "𐑴",
		blues = {
			{"𐑕 𐑙", {.Top}},
			{"𐑔 𐑖 𐑗 𐑹 𐑻", {}},
			{"𐑟 𐑣", {}},
			{"𐑱 𐑲 𐑳 𐑴 𐑸 𐑺 𐑼", {.Top, .X_Height}},
			{"𐑴 𐑻 𐑹", {}},
		},
	},
	{
		name = "Sinhala",
		group = .Default,
		tag = {'S', 'i', 'n', 'h'},
		std_chars = "ට",
		blues = {
			{"ඉ ක ඝ ඳ ප ය ල ෆ", {.Top}},
			{"එ ඔ ඝ ජ ට ථ ධ ර", {}},
			{"ද ඳ උ ල තූ තු බු දු", {}},
		},
	},
	{
		name = "Sundanese",
		group = .Default,
		tag = {'S', 'u', 'n', 'd'},
		std_chars = "᮰",
		blues = {{"ᮋ ᮞ ᮮ ᮽ ᮰ ᮈ", {.Top}}, {"ᮄ ᮔ ᮕ ᮗ ᮰ ᮆ ᮈ ᮉ", {}}, {"ᮼ ᳄", {}}},
	},
	{
		name = "Tamil",
		group = .Default,
		tag = {'T', 'a', 'm', 'l'},
		std_chars = "௦",
		blues = {{"உ ஒ ஓ ற ஈ க ங ச", {.Top}}, {"க ச ல ஶ உ ங ட ப", {}}},
	},
	{
		name = "Tai Viet",
		group = .Default,
		tag = {'T', 'a', 'v', 't'},
		std_chars = "ꪒ ꪫ",
		blues = {{"ꪆ ꪔ ꪒ ꪖ ꪫ", {.Top}}, {"ꪉ ꪫ ꪮ", {}}},
	},
	{
		name = "Telugu",
		group = .Default,
		tag = {'T', 'e', 'l', 'u'},
		std_chars = "౦ ౧",
		blues = {{"ఇ ఌ ఙ ఞ ణ ఱ ౯", {.Top}}, {"అ క చ ర ఽ ౨ ౬", {}}},
	},
	{
		name = "Tifinagh",
		group = .Default,
		tag = {'T', 'f', 'n', 'g'},
		std_chars = "ⵔ",
		blues = {{"ⵔ ⵙ ⵛ ⵞ ⴵ ⴼ ⴹ ⵎ", {.Top}}, {"ⵔ ⵙ ⵛ ⵞ ⴵ ⴼ ⴹ ⵎ", {}}},
	},
	{
		name = "Thai",
		group = .Default,
		tag = {'T', 'h', 'a', 'i'},
		std_chars = "า ๅ ๐",
		blues = {
			{"บ เ แ อ ก า", {.Top, .X_Height}},
			{"บ ป ษ ฯ อ ย ฮ", {}},
			{"ป ฝ ฟ", {.Top}},
			{"โ ใ ไ", {.Top}},
			{"ฎ ฏ ฤ ฦ", {}},
			{"ญ ฐ", {}},
			{"๐ ๑ ๓", {}},
		},
	},
	{
		name = "Vai",
		group = .Default,
		tag = {'V', 'a', 'i', 'i'},
		std_chars = "ꘓ ꖜ ꖴ",
		blues = {{"ꗍ ꘖ ꘙ ꘜ ꖜ ꖝ ꔅ ꕢ", {.Top}}, {"ꗍ ꘖ ꘙ ꗞ ꔅ ꕢ ꖜ ꔆ", {}}},
	},
	{name = "Limbu", group = .Indic, tag = {'L', 'i', 'm', 'b'}, std_chars = "o"},
	{name = "Oriya", group = .Indic, tag = {'O', 'r', 'y', 'a'}, std_chars = "o"},
	{name = "Syloti Nagri", group = .Indic, tag = {'S', 'y', 'l', 'o'}, std_chars = "o"},
	{name = "Tibetan", group = .Indic, tag = {'T', 'i', 'b', 't'}, std_chars = "o"},
	{
		name = "CJKV ideographs",
		group = .Cjk,
		tag = {'H', 'a', 'n', 'i'},
		std_chars = "田 囗",
		blues = {
			{
				"他 们 你 來 們 到 和 地 对 對 就 席 我 时 時 會 来 為 能 舰 說 说 这 這 齊 | 军 同 已 愿 既 星 是 景 民 照 现 現 理 用 置 要 軍 那 配 里 開 雷 露 面 顾",
				{.Top},
			},
			{
				"个 为 人 他 以 们 你 來 個 們 到 和 大 对 對 就 我 时 時 有 来 為 要 說 说 | 主 些 因 它 想 意 理 生 當 看 着 置 者 自 著 裡 过 还 进 進 過 道 還 里 面",
				{},
			},
			{
				" 些 们 你 來 們 到 和 地 她 将 將 就 年 得 情 最 样 樣 理 能 說 说 这 這 通 | 即 吗 吧 听 呢 品 响 嗎 师 師 收 断 斷 明 眼 間 间 际 陈 限 除 陳 随 際 隨",
				{.Horizontal},
			},
			{
				"事 前 學 将 將 情 想 或 政 斯 新 样 樣 民 沒 没 然 特 现 現 球 第 經 谁 起 | 例 別 别 制 动 動 吗 嗎 增 指 明 朝 期 构 物 确 种 調 调 費 费 那 都 間 间",
				{.Horizontal, .Right},
			},
		},
	},
}

// Every style class. The indices are the `STYLE_CLASS_*` constants.
//
// Not written after start; not `rodata`, as each class points at its script's
// entry of the table above.
style_classes := [?]Style_Class {
	{name = "Adlam", index = 0, script = &script_classes[0]},
	{name = "Arabic", index = 1, script = &script_classes[1]},
	{name = "Armenian", index = 2, script = &script_classes[2]},
	{name = "Avestan", index = 3, script = &script_classes[3]},
	{name = "Bamum", index = 4, script = &script_classes[4]},
	{name = "Bengali", index = 5, script = &script_classes[5]},
	{name = "Buhid", index = 6, script = &script_classes[6]},
	{name = "Chakma", index = 7, script = &script_classes[7]},
	{name = "Canadian Syllabics", index = 8, script = &script_classes[8]},
	{name = "Carian", index = 9, script = &script_classes[9]},
	{name = "Cherokee", index = 10, script = &script_classes[10]},
	{name = "Coptic", index = 11, script = &script_classes[11]},
	{name = "Cypriot", index = 12, script = &script_classes[12]},
	{
		name = "Cyrillic petite capitals from capitals",
		index = 13,
		script = &script_classes[13],
		feature = font_types.Tag{'c', '2', 'c', 'p'},
	},
	{
		name = "Cyrillic small capitals from capitals",
		index = 14,
		script = &script_classes[13],
		feature = font_types.Tag{'c', '2', 's', 'c'},
	},
	{
		name = "Cyrillic ordinals",
		index = 15,
		script = &script_classes[13],
		feature = font_types.Tag{'o', 'r', 'd', 'n'},
	},
	{
		name = "Cyrillic petite capitals",
		index = 16,
		script = &script_classes[13],
		feature = font_types.Tag{'p', 'c', 'a', 'p'},
	},
	{name = "Cyrillic ruby", index = 17, script = &script_classes[13], feature = font_types.Tag{'r', 'u', 'b', 'y'}},
	{
		name = "Cyrillic scientific inferiors",
		index = 18,
		script = &script_classes[13],
		feature = font_types.Tag{'s', 'i', 'n', 'f'},
	},
	{
		name = "Cyrillic small capitals",
		index = 19,
		script = &script_classes[13],
		feature = font_types.Tag{'s', 'm', 'c', 'p'},
	},
	{
		name = "Cyrillic subscript",
		index = 20,
		script = &script_classes[13],
		feature = font_types.Tag{'s', 'u', 'b', 's'},
	},
	{
		name = "Cyrillic superscript",
		index = 21,
		script = &script_classes[13],
		feature = font_types.Tag{'s', 'u', 'p', 's'},
	},
	{
		name = "Cyrillic titling",
		index = 22,
		script = &script_classes[13],
		feature = font_types.Tag{'t', 'i', 't', 'l'},
	},
	{name = "Cyrillic", index = 23, script = &script_classes[13]},
	{name = "Devanagari", index = 24, script = &script_classes[14]},
	{name = "Deseret", index = 25, script = &script_classes[15]},
	{name = "Ethiopic", index = 26, script = &script_classes[16]},
	{name = "Georgian (Mkhedruli)", index = 27, script = &script_classes[17]},
	{name = "Georgian (Khutsuri)", index = 28, script = &script_classes[18]},
	{name = "Glagolitic", index = 29, script = &script_classes[19]},
	{name = "Gothic", index = 30, script = &script_classes[20]},
	{
		name = "Greek petite capitals from capitals",
		index = 31,
		script = &script_classes[21],
		feature = font_types.Tag{'c', '2', 'c', 'p'},
	},
	{
		name = "Greek small capitals from capitals",
		index = 32,
		script = &script_classes[21],
		feature = font_types.Tag{'c', '2', 's', 'c'},
	},
	{name = "Greek ordinals", index = 33, script = &script_classes[21], feature = font_types.Tag{'o', 'r', 'd', 'n'}},
	{
		name = "Greek petite capitals",
		index = 34,
		script = &script_classes[21],
		feature = font_types.Tag{'p', 'c', 'a', 'p'},
	},
	{name = "Greek ruby", index = 35, script = &script_classes[21], feature = font_types.Tag{'r', 'u', 'b', 'y'}},
	{
		name = "Greek scientific inferiors",
		index = 36,
		script = &script_classes[21],
		feature = font_types.Tag{'s', 'i', 'n', 'f'},
	},
	{
		name = "Greek small capitals",
		index = 37,
		script = &script_classes[21],
		feature = font_types.Tag{'s', 'm', 'c', 'p'},
	},
	{name = "Greek subscript", index = 38, script = &script_classes[21], feature = font_types.Tag{'s', 'u', 'b', 's'}},
	{
		name = "Greek superscript",
		index = 39,
		script = &script_classes[21],
		feature = font_types.Tag{'s', 'u', 'p', 's'},
	},
	{name = "Greek titling", index = 40, script = &script_classes[21], feature = font_types.Tag{'t', 'i', 't', 'l'}},
	{name = "Greek", index = 41, script = &script_classes[21]},
	{name = "Gujarati", index = 42, script = &script_classes[22]},
	{name = "Gurmukhi", index = 43, script = &script_classes[23]},
	{name = "Hebrew", index = 44, script = &script_classes[24]},
	{name = "Nyiakeng Puachue Hmong", index = 45, script = &script_classes[25]},
	{name = "Kayah Li", index = 46, script = &script_classes[26]},
	{name = "Khmer", index = 47, script = &script_classes[27]},
	{name = "Khmer Symbols", index = 48, script = &script_classes[28]},
	{name = "Kannada", index = 49, script = &script_classes[29]},
	{name = "Lao", index = 50, script = &script_classes[30]},
	{
		name = "Latin petite capitals from capitals",
		index = 51,
		script = &script_classes[31],
		feature = font_types.Tag{'c', '2', 'c', 'p'},
	},
	{
		name = "Latin small capitals from capitals",
		index = 52,
		script = &script_classes[31],
		feature = font_types.Tag{'c', '2', 's', 'c'},
	},
	{name = "Latin ordinals", index = 53, script = &script_classes[31], feature = font_types.Tag{'o', 'r', 'd', 'n'}},
	{
		name = "Latin petite capitals",
		index = 54,
		script = &script_classes[31],
		feature = font_types.Tag{'p', 'c', 'a', 'p'},
	},
	{name = "Latin ruby", index = 55, script = &script_classes[31], feature = font_types.Tag{'r', 'u', 'b', 'y'}},
	{
		name = "Latin scientific inferiors",
		index = 56,
		script = &script_classes[31],
		feature = font_types.Tag{'s', 'i', 'n', 'f'},
	},
	{
		name = "Latin small capitals",
		index = 57,
		script = &script_classes[31],
		feature = font_types.Tag{'s', 'm', 'c', 'p'},
	},
	{name = "Latin subscript", index = 58, script = &script_classes[31], feature = font_types.Tag{'s', 'u', 'b', 's'}},
	{
		name = "Latin superscript",
		index = 59,
		script = &script_classes[31],
		feature = font_types.Tag{'s', 'u', 'p', 's'},
	},
	{name = "Latin titling", index = 60, script = &script_classes[31], feature = font_types.Tag{'t', 'i', 't', 'l'}},
	{name = "Latin", index = 61, script = &script_classes[31]},
	{name = "Latin Subscript Fallback", index = 62, script = &script_classes[32]},
	{name = "Latin Superscript Fallback", index = 63, script = &script_classes[33]},
	{name = "Lisu", index = 64, script = &script_classes[34]},
	{name = "Malayalam", index = 65, script = &script_classes[35]},
	{name = "Medefaidrin", index = 66, script = &script_classes[36]},
	{name = "Mongolian", index = 67, script = &script_classes[37]},
	{name = "Myanmar", index = 68, script = &script_classes[38]},
	{name = "N'Ko", index = 69, script = &script_classes[39]},
	{name = "no script", index = 70, script = &script_classes[40]},
	{name = "Ol Chiki", index = 71, script = &script_classes[41]},
	{name = "Old Turkic", index = 72, script = &script_classes[42]},
	{name = "Osage", index = 73, script = &script_classes[43]},
	{name = "Osmanya", index = 74, script = &script_classes[44]},
	{name = "Hanifi Rohingya", index = 75, script = &script_classes[45]},
	{name = "Saurashtra", index = 76, script = &script_classes[46]},
	{name = "Shavian", index = 77, script = &script_classes[47]},
	{name = "Sinhala", index = 78, script = &script_classes[48]},
	{name = "Sundanese", index = 79, script = &script_classes[49]},
	{name = "Tamil", index = 80, script = &script_classes[50]},
	{name = "Tai Viet", index = 81, script = &script_classes[51]},
	{name = "Telugu", index = 82, script = &script_classes[52]},
	{name = "Tifinagh", index = 83, script = &script_classes[53]},
	{name = "Thai", index = 84, script = &script_classes[54]},
	{name = "Vai", index = 85, script = &script_classes[55]},
	{name = "Limbu", index = 86, script = &script_classes[56]},
	{name = "Oriya", index = 87, script = &script_classes[57]},
	{name = "Syloti Nagri", index = 88, script = &script_classes[58]},
	{name = "Tibetan", index = 89, script = &script_classes[59]},
	{name = "CJKV ideographs", index = 90, script = &script_classes[60]},
}

// `NON_BASE` as a flag of a range's style.
@(private = "file")
NON_BASE :: Glyph_Style(GLYPH_STYLE_NON_BASE)

// The codepoints of each style, in increasing order, as `{first, last, style}`.
@(private, rodata)
style_ranges := [?]Style_Range {
	{32, 93, 61},
	{94, 96, 61 | NON_BASE},
	{97, 125, 61},
	{126, 126, 61 | NON_BASE},
	{127, 127, 61},
	{160, 167, 61},
	{168, 169, 61 | NON_BASE},
	{170, 170, 63},
	{171, 173, 61},
	{174, 176, 61 | NON_BASE},
	{177, 177, 61},
	{178, 179, 63},
	{180, 180, 61 | NON_BASE},
	{181, 183, 61},
	{184, 184, 61 | NON_BASE},
	{185, 186, 63},
	{187, 187, 61},
	{188, 190, 61 | NON_BASE},
	{191, 687, 61},
	{688, 696, 63},
	{697, 735, 61 | NON_BASE},
	{736, 740, 63},
	{741, 879, 61 | NON_BASE},
	{880, 889, 41},
	{890, 890, 41 | NON_BASE},
	{891, 899, 41},
	{900, 901, 41 | NON_BASE},
	{902, 1023, 41},
	{1024, 1154, 23},
	{1155, 1161, 23 | NON_BASE},
	{1162, 1327, 23},
	{1328, 1368, 2},
	{1369, 1375, 2 | NON_BASE},
	{1376, 1423, 2},
	{1424, 1424, 44},
	{1425, 1471, 44 | NON_BASE},
	{1472, 1472, 44},
	{1473, 1474, 44 | NON_BASE},
	{1475, 1475, 44},
	{1476, 1477, 44 | NON_BASE},
	{1478, 1478, 44},
	{1479, 1479, 44 | NON_BASE},
	{1480, 1535, 44},
	{1536, 1541, 1 | NON_BASE},
	{1542, 1551, 1},
	{1552, 1562, 1 | NON_BASE},
	{1563, 1610, 1},
	{1611, 1631, 1 | NON_BASE},
	{1632, 1647, 1},
	{1648, 1648, 1 | NON_BASE},
	{1649, 1749, 1},
	{1750, 1756, 1 | NON_BASE},
	{1757, 1758, 1},
	{1759, 1764, 1 | NON_BASE},
	{1765, 1766, 1},
	{1767, 1768, 1 | NON_BASE},
	{1769, 1769, 1},
	{1770, 1773, 1 | NON_BASE},
	{1774, 1791, 1},
	{1872, 2047, 1},
	{2208, 2258, 1},
	{2259, 2303, 1 | NON_BASE},
	{2304, 2306, 24 | NON_BASE},
	{2307, 2361, 24},
	{2362, 2362, 24 | NON_BASE},
	{2363, 2363, 24},
	{2365, 2368, 24},
	{2369, 2376, 24 | NON_BASE},
	{2377, 2380, 24},
	{2381, 2381, 24 | NON_BASE},
	{2382, 2384, 24},
	{2387, 2391, 24 | NON_BASE},
	{2392, 2401, 24},
	{2402, 2403, 24 | NON_BASE},
	{2406, 2431, 24},
	{2432, 2432, 5},
	{2433, 2433, 5 | NON_BASE},
	{2434, 2491, 5},
	{2492, 2492, 5 | NON_BASE},
	{2493, 2496, 5},
	{2497, 2500, 5 | NON_BASE},
	{2501, 2508, 5},
	{2509, 2509, 5 | NON_BASE},
	{2510, 2529, 5},
	{2530, 2531, 5 | NON_BASE},
	{2532, 2557, 5},
	{2558, 2558, 5 | NON_BASE},
	{2559, 2559, 5},
	{2560, 2560, 43},
	{2561, 2562, 43 | NON_BASE},
	{2563, 2619, 43},
	{2620, 2620, 43 | NON_BASE},
	{2621, 2624, 43},
	{2625, 2641, 43 | NON_BASE},
	{2642, 2671, 43},
	{2672, 2673, 43 | NON_BASE},
	{2674, 2676, 43},
	{2677, 2677, 43 | NON_BASE},
	{2678, 2687, 43},
	{2688, 2688, 42},
	{2689, 2690, 42 | NON_BASE},
	{2691, 2747, 42},
	{2748, 2748, 42 | NON_BASE},
	{2749, 2752, 42},
	{2753, 2760, 42 | NON_BASE},
	{2761, 2764, 42},
	{2765, 2765, 42 | NON_BASE},
	{2766, 2785, 42},
	{2786, 2787, 42 | NON_BASE},
	{2788, 2809, 42},
	{2810, 2815, 42 | NON_BASE},
	{2816, 2816, 87},
	{2817, 2818, 87 | NON_BASE},
	{2819, 2875, 87},
	{2876, 2876, 87 | NON_BASE},
	{2877, 2878, 87},
	{2879, 2879, 87 | NON_BASE},
	{2880, 2880, 87},
	{2881, 2884, 87 | NON_BASE},
	{2885, 2892, 87},
	{2893, 2902, 87 | NON_BASE},
	{2903, 2913, 87},
	{2914, 2915, 87 | NON_BASE},
	{2916, 2943, 87},
	{2944, 2945, 80},
	{2946, 2946, 80 | NON_BASE},
	{2947, 3007, 80},
	{3008, 3010, 80 | NON_BASE},
	{3011, 3020, 80},
	{3021, 3021, 80 | NON_BASE},
	{3022, 3071, 80},
	{3072, 3072, 82 | NON_BASE},
	{3073, 3075, 82},
	{3076, 3076, 82 | NON_BASE},
	{3077, 3133, 82},
	{3134, 3136, 82 | NON_BASE},
	{3137, 3141, 82},
	{3142, 3158, 82 | NON_BASE},
	{3159, 3169, 82},
	{3170, 3171, 82 | NON_BASE},
	{3172, 3199, 82},
	{3200, 3200, 49},
	{3201, 3201, 49 | NON_BASE},
	{3202, 3259, 49},
	{3260, 3260, 49 | NON_BASE},
	{3261, 3262, 49},
	{3263, 3263, 49 | NON_BASE},
	{3264, 3269, 49},
	{3270, 3270, 49 | NON_BASE},
	{3271, 3275, 49},
	{3276, 3277, 49 | NON_BASE},
	{3278, 3297, 49},
	{3298, 3299, 49 | NON_BASE},
	{3300, 3327, 49},
	{3328, 3329, 65 | NON_BASE},
	{3330, 3386, 65},
	{3387, 3388, 65 | NON_BASE},
	{3389, 3404, 65},
	{3405, 3406, 65 | NON_BASE},
	{3407, 3425, 65},
	{3426, 3427, 65 | NON_BASE},
	{3428, 3455, 65},
	{3456, 3529, 78},
	{3530, 3530, 78 | NON_BASE},
	{3531, 3537, 78},
	{3538, 3542, 78 | NON_BASE},
	{3543, 3583, 78},
	{3584, 3632, 84},
	{3633, 3633, 84 | NON_BASE},
	{3634, 3635, 84},
	{3636, 3642, 84 | NON_BASE},
	{3643, 3654, 84},
	{3655, 3662, 84 | NON_BASE},
	{3663, 3711, 84},
	{3712, 3760, 50},
	{3761, 3761, 50 | NON_BASE},
	{3762, 3763, 50},
	{3764, 3772, 50 | NON_BASE},
	{3773, 3783, 50},
	{3784, 3789, 50 | NON_BASE},
	{3790, 3839, 50},
	{3840, 3863, 89},
	{3864, 3865, 89 | NON_BASE},
	{3866, 3892, 89},
	{3893, 3893, 89 | NON_BASE},
	{3894, 3894, 89},
	{3895, 3895, 89 | NON_BASE},
	{3896, 3896, 89},
	{3897, 3897, 89 | NON_BASE},
	{3898, 3901, 89},
	{3902, 3903, 89 | NON_BASE},
	{3904, 3952, 89},
	{3953, 3966, 89 | NON_BASE},
	{3967, 3967, 89},
	{3968, 3972, 89 | NON_BASE},
	{3973, 3973, 89},
	{3974, 3975, 89 | NON_BASE},
	{3976, 3980, 89},
	{3981, 4028, 89 | NON_BASE},
	{4029, 4095, 89},
	{4096, 4140, 68},
	{4141, 4144, 68 | NON_BASE},
	{4145, 4145, 68},
	{4146, 4151, 68 | NON_BASE},
	{4152, 4153, 68},
	{4154, 4154, 68 | NON_BASE},
	{4155, 4156, 68},
	{4157, 4158, 68 | NON_BASE},
	{4159, 4183, 68},
	{4184, 4185, 68 | NON_BASE},
	{4186, 4189, 68},
	{4190, 4192, 68 | NON_BASE},
	{4193, 4208, 68},
	{4209, 4212, 68 | NON_BASE},
	{4213, 4225, 68},
	{4226, 4226, 68 | NON_BASE},
	{4227, 4228, 68},
	{4229, 4230, 68 | NON_BASE},
	{4231, 4236, 68},
	{4237, 4237, 68 | NON_BASE},
	{4238, 4255, 68},
	{4256, 4301, 28},
	{4304, 4351, 27},
	{4352, 4607, 90},
	{4608, 4956, 26},
	{4957, 4959, 26 | NON_BASE},
	{4960, 5023, 26},
	{5024, 5119, 10},
	{5120, 5759, 8},
	{5952, 5969, 6},
	{5970, 5971, 6 | NON_BASE},
	{5972, 5983, 6},
	{6016, 6070, 47},
	{6071, 6077, 47 | NON_BASE},
	{6078, 6085, 47},
	{6086, 6086, 47 | NON_BASE},
	{6087, 6088, 47},
	{6089, 6099, 47 | NON_BASE},
	{6100, 6108, 47},
	{6109, 6109, 47 | NON_BASE},
	{6110, 6143, 47},
	{6144, 6276, 67},
	{6277, 6278, 67 | NON_BASE},
	{6279, 6312, 67},
	{6313, 6313, 67 | NON_BASE},
	{6314, 6319, 67},
	{6320, 6399, 8},
	{6400, 6431, 86},
	{6432, 6434, 86 | NON_BASE},
	{6435, 6438, 86},
	{6439, 6452, 86 | NON_BASE},
	{6453, 6454, 86},
	{6455, 6459, 86 | NON_BASE},
	{6460, 6479, 86},
	{6624, 6655, 48},
	{6832, 6846, 61 | NON_BASE},
	{7040, 7042, 79 | NON_BASE},
	{7043, 7072, 79},
	{7073, 7085, 79 | NON_BASE},
	{7086, 7103, 79},
	{7248, 7295, 71},
	{7296, 7311, 23},
	{7312, 7359, 27},
	{7360, 7375, 79},
	{7424, 7467, 61},
	{7468, 7521, 63},
	{7522, 7530, 62},
	{7531, 7543, 61},
	{7544, 7544, 63},
	{7545, 7578, 61},
	{7579, 7615, 63},
	{7616, 7679, 61 | NON_BASE},
	{7680, 7935, 61},
	{7936, 8124, 41},
	{8125, 8129, 41 | NON_BASE},
	{8130, 8140, 41},
	{8141, 8143, 41 | NON_BASE},
	{8144, 8156, 41},
	{8157, 8159, 41 | NON_BASE},
	{8160, 8172, 41},
	{8173, 8175, 41 | NON_BASE},
	{8176, 8188, 41},
	{8189, 8190, 41 | NON_BASE},
	{8191, 8191, 41},
	{8192, 8214, 61},
	{8215, 8215, 61 | NON_BASE},
	{8216, 8253, 61},
	{8254, 8254, 61 | NON_BASE},
	{8255, 8303, 61},
	{8304, 8319, 63},
	{8320, 8348, 62},
	{8352, 8376, 61},
	{8377, 8377, 24},
	{8378, 8399, 61},
	{8528, 8591, 61},
	{11264, 11359, 29},
	{11360, 11387, 61},
	{11388, 11388, 62},
	{11389, 11389, 63},
	{11390, 11391, 61},
	{11392, 11502, 11},
	{11503, 11505, 11 | NON_BASE},
	{11506, 11519, 11},
	{11520, 11565, 28},
	{11568, 11647, 83},
	{11648, 11743, 26},
	{11744, 11775, 23 | NON_BASE},
	{11776, 11903, 61},
	{11904, 12255, 90},
	{12272, 12329, 90},
	{12330, 12335, 90 | NON_BASE},
	{12336, 12687, 90},
	{12688, 12703, 90 | NON_BASE},
	{12704, 12799, 90},
	{13056, 40959, 90},
	{42192, 42239, 64},
	{42240, 42559, 85},
	{42560, 42606, 23},
	{42607, 42623, 23 | NON_BASE},
	{42624, 42653, 23},
	{42654, 42655, 23 | NON_BASE},
	{42656, 42735, 4},
	{42736, 42737, 4 | NON_BASE},
	{42738, 42751, 4},
	{42784, 42863, 61},
	{42864, 42864, 63},
	{42865, 42887, 61},
	{42888, 42888, 61 | NON_BASE},
	{42889, 42999, 61},
	{43000, 43001, 63},
	{43002, 43002, 61 | NON_BASE},
	{43003, 43007, 61},
	{43008, 43009, 88},
	{43010, 43010, 88 | NON_BASE},
	{43011, 43013, 88},
	{43014, 43014, 88 | NON_BASE},
	{43015, 43018, 88},
	{43019, 43019, 88 | NON_BASE},
	{43020, 43044, 88},
	{43045, 43046, 88 | NON_BASE},
	{43047, 43055, 88},
	{43136, 43137, 76 | NON_BASE},
	{43138, 43187, 76},
	{43188, 43205, 76 | NON_BASE},
	{43206, 43231, 76},
	{43232, 43249, 24 | NON_BASE},
	{43250, 43262, 24},
	{43263, 43263, 24 | NON_BASE},
	{43264, 43301, 46},
	{43302, 43309, 46 | NON_BASE},
	{43310, 43311, 46},
	{43360, 43391, 90},
	{43488, 43492, 68},
	{43493, 43493, 68 | NON_BASE},
	{43494, 43519, 68},
	{43616, 43643, 68},
	{43644, 43644, 68 | NON_BASE},
	{43645, 43647, 68},
	{43648, 43695, 81},
	{43696, 43696, 81 | NON_BASE},
	{43697, 43697, 81},
	{43698, 43700, 81 | NON_BASE},
	{43701, 43702, 81},
	{43703, 43704, 81 | NON_BASE},
	{43705, 43709, 81},
	{43710, 43711, 81 | NON_BASE},
	{43712, 43712, 81},
	{43713, 43713, 81 | NON_BASE},
	{43714, 43743, 81},
	{43776, 43823, 26},
	{43824, 43867, 61},
	{43868, 43871, 63},
	{43872, 43887, 61},
	{43888, 43967, 10},
	{44032, 55295, 90},
	{63744, 64255, 90},
	{64256, 64262, 61},
	{64275, 64279, 2},
	{64285, 64285, 44},
	{64286, 64286, 44 | NON_BASE},
	{64287, 64335, 44},
	{64336, 64433, 1},
	{64434, 64449, 1 | NON_BASE},
	{64450, 65023, 1},
	{65040, 65055, 90},
	{65072, 65103, 90},
	{65136, 65136, 1 | NON_BASE},
	{65137, 65137, 1},
	{65138, 65138, 1 | NON_BASE},
	{65139, 65139, 1},
	{65140, 65140, 1 | NON_BASE},
	{65141, 65141, 1},
	{65142, 65142, 1 | NON_BASE},
	{65143, 65143, 1},
	{65144, 65144, 1 | NON_BASE},
	{65145, 65145, 1},
	{65146, 65146, 1 | NON_BASE},
	{65147, 65147, 1},
	{65148, 65148, 1 | NON_BASE},
	{65149, 65149, 1},
	{65150, 65150, 1 | NON_BASE},
	{65151, 65279, 1},
	{65280, 65519, 90},
	{66208, 66271, 9},
	{66352, 66383, 30},
	{66560, 66639, 25},
	{66640, 66687, 77},
	{66688, 66735, 74},
	{66736, 66815, 73},
	{67584, 67647, 12},
	{68352, 68408, 3},
	{68409, 68415, 3 | NON_BASE},
	{68608, 68687, 72},
	{68864, 68927, 75},
	{69888, 69890, 7 | NON_BASE},
	{69891, 69926, 7},
	{69927, 69940, 7 | NON_BASE},
	{69941, 69957, 7},
	{69958, 69958, 7 | NON_BASE},
	{69959, 69967, 7},
	{71264, 71295, 67},
	{93760, 93855, 66},
	{110592, 110895, 90},
	{119552, 119647, 90},
	{119808, 120831, 61},
	{122880, 122927, 29 | NON_BASE},
	{123136, 123215, 45},
	{125184, 125258, 0 | NON_BASE},
	{125259, 125279, 0},
	{126464, 126719, 1},
	{131072, 173791, 90},
	{173824, 191471, 90},
	{194560, 195103, 90},
}
