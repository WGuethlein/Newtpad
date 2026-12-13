// Layer: base -- the named character references the HTML reader decodes.
//
// GENERATED from Python's html.entities.name2codepoint (exactly the HTML 4.01 set
// of 252 names: Latin-1, symbols and Greek, arrows, math basics, typography) plus
// `apos`. 253 names, sorted by byte, looked up by binary search. The full HTML5
// table (2,231 names, ~30 KB) does not fit the size budget (spec §3.4, §10).
//
// Packed for size: one string of every name back to back, the start of each name
// in it, and each name's code point (all are in the BMP, so u16).
package base

HTML_ENTITY_COUNT :: 253

@(private = "file")
@(rodata)
HTML_ENTITY_NAMES := "AEligAacuteAcircAgraveAlphaAringAtildeAumlBetaCcedilChiDaggerDeltaETHEacuteEcircEgrave" +
	"EpsilonEtaEumlGammaIacuteIcircIgraveIotaIumlKappaLambdaMuNtildeNuOEligOacuteOcircOgrave" +
	"OmegaOmicronOslashOtildeOumlPhiPiPrimePsiRhoScaronSigmaTHORNTauThetaUacuteUcircUgrave" +
	"UpsilonUumlXiYacuteYumlZetaaacuteacircacuteaeligagravealefsymalphaampandangaposaringasymp" +
	"atildeaumlbdquobetabrvbarbullcapccedilcedilcentchicircclubscongcopycrarrcupcurrendArr" +
	"daggerdarrdegdeltadiamsdivideeacuteecircegraveemptyemspenspepsilonequivetaetheumleuroexist" +
	"fnofforallfrac12frac14frac34fraslgammagegthArrharrheartshellipiacuteicirciexcligraveimage" +
	"infinintiotaiquestisiniumlkappalArrlambdalanglaquolarrlceilldquolelfloorlowastlozlrmlsaquo" +
	"lsquoltmacrmdashmicromiddotminusmunablanbspndashneninotnotinnsubntildenuoacuteocircoelig" +
	"ograveolineomegaomicronoplusorordfordmoslashotildeotimesoumlparapartpermilperpphipipiv" +
	"plusmnpoundprimeprodproppsiquotrArrradicrangraquorarrrceilrdquorealregrfloorrhorlmrsaquo" +
	"rsquosbquoscaronsdotsectshysigmasigmafsimspadessubsubesumsupsup1sup2sup3supeszligtauthere4" +
	"thetathetasymthinspthorntildetimestradeuArruacuteuarrucircugraveumlupsihupsilonuumlweierp" +
	"xiyacuteyenyumlzetazwjzwnj"

@(private = "file")
HTML_ENTITY_OFFS := [HTML_ENTITY_COUNT + 1]u16{
	0, 5, 11, 16, 22, 27, 32, 38, 42, 46, 52, 55, 61, 66, 69, 75,
	80, 86, 93, 96, 100, 105, 111, 116, 122, 126, 130, 135, 141, 143, 149, 151,
	156, 162, 167, 173, 178, 185, 191, 197, 201, 204, 206, 211, 214, 217, 223, 228,
	233, 236, 241, 247, 252, 258, 265, 269, 271, 277, 281, 285, 291, 296, 301, 306,
	312, 319, 324, 327, 330, 333, 337, 342, 347, 353, 357, 362, 366, 372, 376, 379,
	385, 390, 394, 397, 401, 406, 410, 414, 419, 422, 428, 432, 438, 442, 445, 450,
	455, 461, 467, 472, 478, 483, 487, 491, 498, 503, 506, 509, 513, 517, 522, 526,
	532, 538, 544, 550, 555, 560, 562, 564, 568, 572, 578, 584, 590, 595, 600, 606,
	611, 616, 619, 623, 629, 633, 637, 642, 646, 652, 656, 661, 665, 670, 675, 677,
	683, 689, 692, 695, 701, 706, 708, 712, 717, 722, 728, 733, 735, 740, 744, 749,
	751, 753, 756, 761, 765, 771, 773, 779, 784, 789, 795, 800, 805, 812, 817, 819,
	823, 827, 833, 839, 845, 849, 853, 857, 863, 867, 870, 872, 875, 881, 886, 891,
	895, 899, 902, 906, 910, 915, 919, 924, 928, 933, 938, 942, 945, 951, 954, 957,
	963, 968, 973, 979, 983, 987, 990, 995, 1001, 1004, 1010, 1013, 1017, 1020, 1023, 1027,
	1031, 1035, 1039, 1044, 1047, 1053, 1058, 1066, 1072, 1077, 1082, 1087, 1092, 1096, 1102, 1106,
	1111, 1117, 1120, 1125, 1132, 1136, 1142, 1144, 1150, 1153, 1157, 1161, 1164, 1168,
}

@(private = "file")
HTML_ENTITY_CPS := [HTML_ENTITY_COUNT]u16{
	198, 193, 194, 192, 913, 197, 195, 196, 914, 199, 935, 8225, 916, 208, 201, 202,
	200, 917, 919, 203, 915, 205, 206, 204, 921, 207, 922, 923, 924, 209, 925, 338,
	211, 212, 210, 937, 927, 216, 213, 214, 934, 928, 8243, 936, 929, 352, 931, 222,
	932, 920, 218, 219, 217, 933, 220, 926, 221, 376, 918, 225, 226, 180, 230, 224,
	8501, 945, 38, 8743, 8736, 39, 229, 8776, 227, 228, 8222, 946, 166, 8226, 8745, 231,
	184, 162, 967, 710, 9827, 8773, 169, 8629, 8746, 164, 8659, 8224, 8595, 176, 948, 9830,
	247, 233, 234, 232, 8709, 8195, 8194, 949, 8801, 951, 240, 235, 8364, 8707, 402, 8704,
	189, 188, 190, 8260, 947, 8805, 62, 8660, 8596, 9829, 8230, 237, 238, 161, 236, 8465,
	8734, 8747, 953, 191, 8712, 239, 954, 8656, 955, 9001, 171, 8592, 8968, 8220, 8804, 8970,
	8727, 9674, 8206, 8249, 8216, 60, 175, 8212, 181, 183, 8722, 956, 8711, 160, 8211, 8800,
	8715, 172, 8713, 8836, 241, 957, 243, 244, 339, 242, 8254, 969, 959, 8853, 8744, 170,
	186, 248, 245, 8855, 246, 182, 8706, 8240, 8869, 966, 960, 982, 177, 163, 8242, 8719,
	8733, 968, 34, 8658, 8730, 9002, 187, 8594, 8969, 8221, 8476, 174, 8971, 961, 8207, 8250,
	8217, 8218, 353, 8901, 167, 173, 963, 962, 8764, 9824, 8834, 8838, 8721, 8835, 185, 178,
	179, 8839, 223, 964, 8756, 952, 977, 8201, 254, 732, 215, 8482, 8657, 250, 8593, 251,
	249, 168, 978, 965, 252, 8472, 958, 253, 165, 255, 950, 8205, 8204,
}

// The code point of the named reference `name` (without `&` and `;`), or -1.
// Case-sensitive, as the standard is (`&Eacute;` and `&eacute;` differ).
@(optimization_mode = "favor_size")
html_entity_lookup :: proc(name: string) -> int {
	lo, hi := 0, HTML_ENTITY_COUNT
	for lo < hi {
		mid := (lo + hi) / 2
		cand := HTML_ENTITY_NAMES[HTML_ENTITY_OFFS[mid]:HTML_ENTITY_OFFS[mid + 1]]
		if cand == name {return int(HTML_ENTITY_CPS[mid])}
		if cand < name {lo = mid + 1} else {hi = mid}
	}
	return -1
}

// The i-th name in the table, for the test that checks it is sorted.
html_entity_name_at :: proc(i: int) -> string {
	return HTML_ENTITY_NAMES[HTML_ENTITY_OFFS[i]:HTML_ENTITY_OFFS[i + 1]]
}
