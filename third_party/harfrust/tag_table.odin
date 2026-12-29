package mln_third_party_harfrust

import "core:container/small_array"
import font_types "mln:third_party/font_types"

// HarfBuzz's `gen-tag-table.py` generated these tables, the entries in comments
// included: their tag is the upper case of the subtag, which
// `tags_from_language` gives without them.

// A BCP 47 language subtag and the OpenType language system tag it maps to.
@(private)
Lang_Tag :: struct {
	// Padded with zero bytes.
	language: [4]u8,
	// All zero when the language has no OpenType tag, though its subtag reads
	// like one.
	tag:      font_types.Tag,
}

// The OpenType language system tags of BCP 47 language subtags, sorted by
// subtag; a subtag with several tags has them in preference order.
@(private, rodata)
open_type_languages := [?]Lang_Tag {
	{{'a', 'a', 0, 0}, {'A', 'F', 'R', ' '}}, // Afar
	{{'a', 'a', 'e', 0}, {'S', 'Q', 'I', ' '}}, // Arbëreshë Albanian -> Albanian
	{{'a', 'a', 'o', 0}, {'A', 'R', 'A', ' '}}, // Algerian Saharan Arabic -> Arabic
	// {{'a', 'a', 'q', 0}, {'A', 'A', 'Q', ' '}}, // Eastern Abnaki -> Eastern Abenaki
	{{'a', 'a', 't', 0}, {'S', 'Q', 'I', ' '}}, // Arvanitika Albanian -> Albanian
	{{'a', 'b', 0, 0}, {'A', 'B', 'K', ' '}}, // Abkhazian
	{{'a', 'b', 'a', 0}, {0, 0, 0, 0}}, // Abé != Abaza
	{{'a', 'b', 'h', 0}, {'A', 'R', 'A', ' '}}, // Tajiki Arabic -> Arabic
	{{'a', 'b', 'q', 0}, {'A', 'B', 'A', ' '}}, // Abaza
	{{'a', 'b', 's', 0}, {'C', 'P', 'P', ' '}}, // Ambonese Malay -> Creoles
	{{'a', 'b', 'v', 0}, {'A', 'R', 'A', ' '}}, // Baharna Arabic -> Arabic
	{{'a', 'c', 'f', 0}, {'F', 'A', 'N', ' '}}, // Saint Lucian Creole French -> French Antillean
	{{'a', 'c', 'f', 0}, {'C', 'P', 'P', ' '}}, // Saint Lucian Creole French -> Creoles
	// {{'a', 'c', 'h', 0}, {'A', 'C', 'H', ' '}}, // Acoli -> Acholi
	{{'a', 'c', 'm', 0}, {'A', 'R', 'A', ' '}}, // Mesopotamian Arabic -> Arabic
	{{'a', 'c', 'q', 0}, {'A', 'R', 'A', ' '}}, // Ta'izzi-Adeni Arabic -> Arabic
	{{'a', 'c', 'r', 0}, {'A', 'C', 'R', ' '}}, // Achi
	{{'a', 'c', 'r', 0}, {'M', 'Y', 'N', ' '}}, // Achi -> Mayan
	{{'a', 'c', 'w', 0}, {'A', 'R', 'A', ' '}}, // Hijazi Arabic -> Arabic
	{{'a', 'c', 'x', 0}, {'A', 'R', 'A', ' '}}, // Omani Arabic -> Arabic
	{{'a', 'c', 'y', 0}, {'A', 'C', 'Y', ' '}}, // Cypriot Arabic
	{{'a', 'c', 'y', 0}, {'A', 'R', 'A', ' '}}, // Cypriot Arabic -> Arabic
	{{'a', 'd', 'a', 0}, {'D', 'N', 'G', ' '}}, // Adangme -> Dangme
	{{'a', 'd', 'f', 0}, {'A', 'R', 'A', ' '}}, // Dhofari Arabic -> Arabic
	{{'a', 'd', 'p', 0}, {'D', 'Z', 'N', ' '}}, // Adap (retired code) -> Dzongkha
	// {{'a', 'd', 'y', 0}, {'A', 'D', 'Y', ' '}}, // Adyghe
	{{'a', 'e', 'b', 0}, {'A', 'R', 'A', ' '}}, // Tunisian Arabic -> Arabic
	{{'a', 'e', 'c', 0}, {'A', 'R', 'A', ' '}}, // Saidi Arabic -> Arabic
	{{'a', 'f', 0, 0}, {'A', 'F', 'K', ' '}}, // Afrikaans
	{{'a', 'f', 'b', 0}, {'A', 'R', 'A', ' '}}, // Gulf Arabic -> Arabic
	{{'a', 'f', 'k', 0}, {0, 0, 0, 0}}, // Nanubae != Afrikaans
	{{'a', 'f', 's', 0}, {'C', 'P', 'P', ' '}}, // Afro-Seminole Creole -> Creoles
	{{'a', 'g', 'u', 0}, {'M', 'Y', 'N', ' '}}, // Aguacateco -> Mayan
	{{'a', 'g', 'w', 0}, {0, 0, 0, 0}}, // Kahua != Agaw
	{{'a', 'h', 'g', 0}, {'A', 'G', 'W', ' '}}, // Qimant -> Agaw
	{{'a', 'h', 't', 0}, {'A', 'T', 'H', ' '}}, // Ahtena -> Athapaskan
	{{'a', 'i', 'g', 0}, {'C', 'P', 'P', ' '}}, // Antigua and Barbuda Creole English -> Creoles
	{{'a', 'i', 'i', 0}, {'S', 'W', 'A', ' '}}, // Assyrian Neo-Aramaic -> Swadaya Aramaic
	{{'a', 'i', 'i', 0}, {'S', 'Y', 'R', ' '}}, // Assyrian Neo-Aramaic -> Syriac
	// {{'a', 'i', 'o', 0}, {'A', 'I', 'O', ' '}}, // Aiton
	{{'a', 'i', 'w', 0}, {'A', 'R', 'I', ' '}}, // Aari
	{{'a', 'j', 'p', 0}, {'A', 'R', 'A', ' '}}, // South Levantine Arabic (retired code) -> Arabic
	{{'a', 'j', 't', 0}, {'A', 'R', 'A', ' '}}, // Judeo-Tunisian Arabic (retired code) -> Arabic
	{{'a', 'k', 0, 0}, {'A', 'K', 'A', ' '}}, // Akan [macrolanguage]
	{{'a', 'k', 'b', 0}, {'A', 'K', 'B', ' '}}, // Batak Angkola
	{{'a', 'k', 'b', 0}, {'B', 'T', 'K', ' '}}, // Batak Angkola -> Batak
	{{'a', 'l', 'n', 0}, {'S', 'Q', 'I', ' '}}, // Gheg Albanian -> Albanian
	{{'a', 'l', 's', 0}, {'S', 'Q', 'I', ' '}}, // Tosk Albanian -> Albanian
	// {{'a', 'l', 't', 0}, {'A', 'L', 'T', ' '}}, // Southern Altai -> Altai
	{{'a', 'm', 0, 0}, {'A', 'M', 'H', ' '}}, // Amharic
	{{'a', 'm', 'f', 0}, {'H', 'B', 'N', ' '}}, // Hamer-Banna -> Hammer-Banna
	{{'a', 'm', 'w', 0}, {'S', 'Y', 'R', ' '}}, // Western Neo-Aramaic -> Syriac
	{{'a', 'n', 0, 0}, {'A', 'R', 'G', ' '}}, // Aragonese
	// {{'a', 'n', 'g', 0}, {'A', 'N', 'G', ' '}}, // Old English (ca. 450-1100) -> Anglo-Saxon
	{{'a', 'o', 'a', 0}, {'C', 'P', 'P', ' '}}, // Angolar -> Creoles
	{{'a', 'p', 'a', 0}, {'A', 'T', 'H', ' '}}, // Apache [collection] -> Athapaskan
	{{'a', 'p', 'c', 0}, {'A', 'R', 'A', ' '}}, // Levantine Arabic -> Arabic
	{{'a', 'p', 'd', 0}, {'A', 'R', 'A', ' '}}, // Sudanese Arabic -> Arabic
	{{'a', 'p', 'j', 0}, {'A', 'T', 'H', ' '}}, // Jicarilla Apache -> Athapaskan
	{{'a', 'p', 'k', 0}, {'A', 'T', 'H', ' '}}, // Kiowa Apache -> Athapaskan
	{{'a', 'p', 'l', 0}, {'A', 'T', 'H', ' '}}, // Lipan Apache -> Athapaskan
	{{'a', 'p', 'm', 0}, {'A', 'T', 'H', ' '}}, // Mescalero-Chiricahua Apache -> Athapaskan
	{{'a', 'p', 'w', 0}, {'A', 'T', 'H', ' '}}, // Western Apache -> Athapaskan
	{{'a', 'r', 0, 0}, {'A', 'R', 'A', ' '}}, // Arabic [macrolanguage]
	{{'a', 'r', 'b', 0}, {'A', 'R', 'A', ' '}}, // Standard Arabic -> Arabic
	{{'a', 'r', 'i', 0}, {0, 0, 0, 0}}, // Arikara != Aari
	{{'a', 'r', 'k', 0}, {0, 0, 0, 0}}, // Arikapú != Rakhine
	{{'a', 'r', 'n', 0}, {'M', 'A', 'P', ' '}}, // Mapudungun
	{{'a', 'r', 'q', 0}, {'A', 'R', 'A', ' '}}, // Algerian Arabic -> Arabic
	{{'a', 'r', 's', 0}, {'A', 'R', 'A', ' '}}, // Najdi Arabic -> Arabic
	{{'a', 'r', 'y', 0}, {'M', 'O', 'R', ' '}}, // Moroccan Arabic -> Moroccan
	{{'a', 'r', 'y', 0}, {'A', 'R', 'A', ' '}}, // Moroccan Arabic -> Arabic
	{{'a', 'r', 'z', 0}, {'A', 'R', 'A', ' '}}, // Egyptian Arabic -> Arabic
	{{'a', 's', 0, 0}, {'A', 'S', 'M', ' '}}, // Assamese
	// {{'a', 's', 't', 0}, {'A', 'S', 'T', ' '}}, // Asturian
	// {{'a', 't', 'h', 0}, {'A', 'T', 'H', ' '}}, // Athapascan [collection] -> Athapaskan
	{{'a', 't', 'j', 0}, {'R', 'C', 'R', ' '}}, // Atikamekw -> R-Cree
	// {{'a', 't', 's', 0}, {'A', 'T', 'S', ' '}}, // Gros Ventre (Atsina)
	{{'a', 't', 'v', 0}, {'A', 'L', 'T', ' '}}, // Northern Altai -> Altai
	{{'a', 'u', 'j', 0}, {'B', 'B', 'R', ' '}}, // Awjilah -> Berber
	{{'a', 'u', 'z', 0}, {'A', 'R', 'A', ' '}}, // Uzbeki Arabic -> Arabic
	{{'a', 'v', 0, 0}, {'A', 'V', 'R', ' '}}, // Avaric -> Avar
	{{'a', 'v', 'l', 0}, {'A', 'R', 'A', ' '}}, // Eastern Egyptian Bedawi Arabic -> Arabic
	// {{'a', 'v', 'n', 0}, {'A', 'V', 'N', ' '}}, // Avatime
	// {{'a', 'w', 'a', 0}, {'A', 'W', 'A', ' '}}, // Awadhi
	{{'a', 'y', 0, 0}, {'A', 'Y', 'M', ' '}}, // Aymara [macrolanguage]
	{{'a', 'y', 'c', 0}, {'A', 'Y', 'M', ' '}}, // Southern Aymara -> Aymara
	{{'a', 'y', 'h', 0}, {'A', 'R', 'A', ' '}}, // Hadrami Arabic -> Arabic
	{{'a', 'y', 'l', 0}, {'A', 'R', 'A', ' '}}, // Libyan Arabic -> Arabic
	{{'a', 'y', 'n', 0}, {'A', 'R', 'A', ' '}}, // Sanaani Arabic -> Arabic
	{{'a', 'y', 'p', 0}, {'A', 'R', 'A', ' '}}, // North Mesopotamian Arabic -> Arabic
	{{'a', 'y', 'r', 0}, {'A', 'Y', 'M', ' '}}, // Central Aymara -> Aymara
	{{'a', 'z', 0, 0}, {'A', 'Z', 'E', ' '}}, // Azerbaijani [macrolanguage]
	{{'a', 'z', 'b', 0}, {'A', 'Z', 'B', ' '}}, // South Azerbaijani -> Torki
	{{'a', 'z', 'b', 0}, {'A', 'Z', 'E', ' '}}, // South Azerbaijani -> Azerbaijani
	{{'a', 'z', 'd', 0}, {'N', 'A', 'H', ' '}}, // Eastern Durango Nahuatl -> Nahuatl
	{{'a', 'z', 'j', 0}, {'A', 'Z', 'E', ' '}}, // North Azerbaijani -> Azerbaijani
	{{'a', 'z', 'n', 0}, {'N', 'A', 'H', ' '}}, // Western Durango Nahuatl -> Nahuatl
	{{'a', 'z', 'z', 0}, {'N', 'A', 'H', ' '}}, // Highland Puebla Nahuatl -> Nahuatl
	{{'b', 'a', 0, 0}, {'B', 'S', 'H', ' '}}, // Bashkir
	{{'b', 'a', 'd', 0}, {'B', 'A', 'D', '0'}}, // Banda [collection]
	{{'b', 'a', 'g', 0}, {0, 0, 0, 0}}, // Tuki != Baghelkhandi
	{{'b', 'a', 'h', 0}, {'C', 'P', 'P', ' '}}, // Bahamas Creole English -> Creoles
	{{'b', 'a', 'i', 0}, {'B', 'M', 'L', ' '}}, // Bamileke [collection]
	{{'b', 'a', 'l', 0}, {'B', 'L', 'I', ' '}}, // Baluchi [macrolanguage]
	// {{'b', 'a', 'n', 0}, {'B', 'A', 'N', ' '}}, // Balinese
	// {{'b', 'a', 'r', 0}, {'B', 'A', 'R', ' '}}, // Bavarian
	{{'b', 'a', 'u', 0}, {0, 0, 0, 0}}, // Bada (Nigeria) != Baulé
	{{'b', 'b', 'c', 0}, {'B', 'B', 'C', ' '}}, // Batak Toba
	{{'b', 'b', 'c', 0}, {'B', 'T', 'K', ' '}}, // Batak Toba -> Batak
	{{'b', 'b', 'j', 0}, {'B', 'M', 'L', ' '}}, // Ghomálá' -> Bamileke
	{{'b', 'b', 'p', 0}, {'B', 'A', 'D', '0'}}, // West Central Banda -> Banda
	{{'b', 'b', 'r', 0}, {0, 0, 0, 0}}, // Girawa != Berber
	{{'b', 'b', 'z', 0}, {'A', 'R', 'A', ' '}}, // Babalia Creole Arabic (retired code) -> Arabic
	{{'b', 'c', 'c', 0}, {'B', 'L', 'I', ' '}}, // Southern Balochi -> Baluchi
	{{'b', 'c', 'h', 0}, {0, 0, 0, 0}}, // Bariai != Bench
	{{'b', 'c', 'i', 0}, {'B', 'A', 'U', ' '}}, // Baoulé -> Baulé
	{{'b', 'c', 'l', 0}, {'B', 'I', 'K', ' '}}, // Central Bikol -> Bikol
	{{'b', 'c', 'q', 0}, {'B', 'C', 'H', ' '}}, // Bench
	{{'b', 'c', 'r', 0}, {'A', 'T', 'H', ' '}}, // Babine -> Athapaskan
	// {{'b', 'd', 'c', 0}, {'B', 'D', 'C', ' '}}, // Emberá-Baudó
	// {{'b', 'd', 'y', 0}, {'B', 'D', 'Y', ' '}}, // Bandjalang
	{{'b', 'e', 0, 0}, {'B', 'E', 'L', ' '}}, // Belarusian
	{{'b', 'e', 'a', 0}, {'A', 'T', 'H', ' '}}, // Beaver -> Athapaskan
	{{'b', 'e', 'b', 0}, {'B', 'T', 'I', ' '}}, // Bebele -> Beti
	// {{'b', 'e', 'm', 0}, {'B', 'E', 'M', ' '}}, // Bemba (Zambia)
	{{'b', 'e', 'r', 0}, {'B', 'B', 'R', ' '}}, // Berber [collection]
	{{'b', 'e', 'w', 0}, {'C', 'P', 'P', ' '}}, // Betawi -> Creoles
	{{'b', 'f', 'l', 0}, {'B', 'A', 'D', '0'}}, // Banda-Ndélé -> Banda
	{{'b', 'f', 'q', 0}, {'B', 'A', 'D', ' '}}, // Badaga
	{{'b', 'f', 't', 0}, {'B', 'L', 'T', ' '}}, // Balti
	{{'b', 'f', 'u', 0}, {'L', 'A', 'H', ' '}}, // Gahri -> Lahuli
	{{'b', 'f', 'y', 0}, {'B', 'A', 'G', ' '}}, // Bagheli -> Baghelkhandi
	{{'b', 'g', 0, 0}, {'B', 'G', 'R', ' '}}, // Bulgarian
	// {{'b', 'g', 'c', 0}, {'B', 'G', 'C', ' '}}, // Haryanvi
	{{'b', 'g', 'n', 0}, {'B', 'L', 'I', ' '}}, // Western Balochi -> Baluchi
	{{'b', 'g', 'p', 0}, {'B', 'L', 'I', ' '}}, // Eastern Balochi -> Baluchi
	{{'b', 'g', 'q', 0}, {'B', 'G', 'Q', ' '}}, // Bagri
	{{'b', 'g', 'q', 0}, {'R', 'A', 'J', ' '}}, // Bagri -> Rajasthani
	{{'b', 'g', 'r', 0}, {'Q', 'I', 'N', ' '}}, // Bawm Chin -> Chin
	{{'b', 'h', 'b', 0}, {'B', 'H', 'I', ' '}}, // Bhili
	// {{'b', 'h', 'i', 0}, {'B', 'H', 'I', ' '}}, // Bhilali -> Bhili
	{{'b', 'h', 'k', 0}, {'B', 'I', 'K', ' '}}, // Albay Bicolano (retired code) -> Bikol
	// {{'b', 'h', 'o', 0}, {'B', 'H', 'O', ' '}}, // Bhojpuri
	{{'b', 'h', 'r', 0}, {'M', 'L', 'G', ' '}}, // Bara Malagasy -> Malagasy
	{{'b', 'i', 0, 0}, {'B', 'I', 'S', ' '}}, // Bislama
	{{'b', 'i', 0, 0}, {'C', 'P', 'P', ' '}}, // Bislama -> Creoles
	// {{'b', 'i', 'k', 0}, {'B', 'I', 'K', ' '}}, // Bikol [macrolanguage]
	{{'b', 'i', 'l', 0}, {0, 0, 0, 0}}, // Bile != Bilen
	{{'b', 'i', 'n', 0}, {'E', 'D', 'O', ' '}}, // Edo
	{{'b', 'i', 'u', 0}, {'Q', 'I', 'N', ' '}}, // Biete -> Chin
	// {{'b', 'j', 'j', 0}, {'B', 'J', 'J', ' '}}, // Kanauji
	{{'b', 'j', 'n', 0}, {'M', 'L', 'Y', ' '}}, // Banjar -> Malay
	{{'b', 'j', 'o', 0}, {'B', 'A', 'D', '0'}}, // Mid-Southern Banda -> Banda
	{{'b', 'j', 'q', 0}, {'M', 'L', 'G', ' '}}, // Southern Betsimisaraka Malagasy (retired code) -> Malagasy
	{{'b', 'j', 's', 0}, {'C', 'P', 'P', ' '}}, // Bajan -> Creoles
	{{'b', 'j', 't', 0}, {'B', 'L', 'N', ' '}}, // Balanta-Ganja -> Balante
	{{'b', 'k', 'f', 0}, {0, 0, 0, 0}}, // Beeke != Blackfoot
	{{'b', 'k', 'o', 0}, {'B', 'M', 'L', ' '}}, // Kwa' -> Bamileke
	{{'b', 'l', 'a', 0}, {'B', 'K', 'F', ' '}}, // Siksika -> Blackfoot
	{{'b', 'l', 'e', 0}, {'B', 'L', 'N', ' '}}, // Balanta-Kentohe -> Balante
	{{'b', 'l', 'g', 0}, {'I', 'B', 'A', ' '}}, // Balau (retired code) -> Iban
	{{'b', 'l', 'i', 0}, {0, 0, 0, 0}}, // Bolia != Baluchi
	{{'b', 'l', 'k', 0}, {'B', 'L', 'K', ' '}}, // Pa’o Karen
	{{'b', 'l', 'k', 0}, {'K', 'R', 'N', ' '}}, // Pa'o Karen -> Karen
	{{'b', 'l', 'n', 0}, {'B', 'I', 'K', ' '}}, // Southern Catanduanes Bikol -> Bikol
	{{'b', 'l', 't', 0}, {0, 0, 0, 0}}, // Tai Dam != Balti
	{{'b', 'm', 0, 0}, {'B', 'M', 'B', ' '}}, // Bambara (Bamanankan)
	{{'b', 'm', 'b', 0}, {0, 0, 0, 0}}, // Bembe != Bambara (Bamanankan)
	{{'b', 'm', 'l', 0}, {0, 0, 0, 0}}, // Bomboli != Bamileke
	{{'b', 'm', 'm', 0}, {'M', 'L', 'G', ' '}}, // Northern Betsimisaraka Malagasy -> Malagasy
	{{'b', 'n', 0, 0}, {'B', 'E', 'N', ' '}}, // Bangla
	{{'b', 'o', 0, 0}, {'T', 'I', 'B', ' '}}, // Tibetan
	{{'b', 'p', 'd', 0}, {'B', 'A', 'D', '0'}}, // Banda-Banda -> Banda
	{{'b', 'p', 'l', 0}, {'C', 'P', 'P', ' '}}, // Broome Pearling Lugger Pidgin -> Creoles
	{{'b', 'p', 'q', 0}, {'C', 'P', 'P', ' '}}, // Banda Malay -> Creoles
	// {{'b', 'p', 'y', 0}, {'B', 'P', 'Y', ' '}}, // Bishnupriya -> Bishnupriya Manipuri
	{{'b', 'q', 'i', 0}, {'L', 'R', 'C', ' '}}, // Bakhtiari -> Luri
	{{'b', 'q', 'k', 0}, {'B', 'A', 'D', '0'}}, // Banda-Mbrès -> Banda
	{{'b', 'r', 0, 0}, {'B', 'R', 'E', ' '}}, // Breton
	{{'b', 'r', 'a', 0}, {'B', 'R', 'I', ' '}}, // Braj -> Braj Bhasha
	{{'b', 'r', 'c', 0}, {'C', 'P', 'P', ' '}}, // Berbice Creole Dutch -> Creoles
	// {{'b', 'r', 'h', 0}, {'B', 'R', 'H', ' '}}, // Brahui
	{{'b', 'r', 'i', 0}, {0, 0, 0, 0}}, // Mokpwe != Braj Bhasha
	{{'b', 'r', 'm', 0}, {0, 0, 0, 0}}, // Barambu != Burmese
	// {{'b', 'r', 'x', 0}, {'B', 'R', 'X', ' '}}, // Bodo (India)
	{{'b', 's', 0, 0}, {'B', 'O', 'S', ' '}}, // Bosnian
	{{'b', 's', 'h', 0}, {0, 0, 0, 0}}, // Kati != Bashkir
	// {{'b', 's', 'k', 0}, {'B', 'S', 'K', ' '}}, // Burushaski
	{{'b', 't', 'b', 0}, {'B', 'T', 'I', ' '}}, // Beti (Cameroon) (retired code)
	{{'b', 't', 'd', 0}, {'B', 'T', 'D', ' '}}, // Batak Dairi (Pakpak)
	{{'b', 't', 'd', 0}, {'B', 'T', 'K', ' '}}, // Batak Dairi -> Batak
	{{'b', 't', 'i', 0}, {0, 0, 0, 0}}, // Burate != Beti
	{{'b', 't', 'j', 0}, {'M', 'L', 'Y', ' '}}, // Bacanese Malay -> Malay
	// {{'b', 't', 'k', 0}, {'B', 'T', 'K', ' '}}, // Batak [collection]
	{{'b', 't', 'm', 0}, {'B', 'T', 'M', ' '}}, // Batak Mandailing
	{{'b', 't', 'm', 0}, {'B', 'T', 'K', ' '}}, // Batak Mandailing -> Batak
	{{'b', 't', 'o', 0}, {'B', 'I', 'K', ' '}}, // Rinconada Bikol -> Bikol
	{{'b', 't', 's', 0}, {'B', 'T', 'S', ' '}}, // Batak Simalungun
	{{'b', 't', 's', 0}, {'B', 'T', 'K', ' '}}, // Batak Simalungun -> Batak
	{{'b', 't', 'x', 0}, {'B', 'T', 'X', ' '}}, // Batak Karo
	{{'b', 't', 'x', 0}, {'B', 'T', 'K', ' '}}, // Batak Karo -> Batak
	{{'b', 't', 'z', 0}, {'B', 'T', 'Z', ' '}}, // Batak Alas-Kluet
	{{'b', 't', 'z', 0}, {'B', 'T', 'K', ' '}}, // Batak Alas-Kluet -> Batak
	// {{'b', 'u', 'g', 0}, {'B', 'U', 'G', ' '}}, // Buginese -> Bugis
	{{'b', 'u', 'm', 0}, {'B', 'T', 'I', ' '}}, // Bulu (Cameroon) -> Beti
	{{'b', 'v', 'e', 0}, {'M', 'L', 'Y', ' '}}, // Berau Malay -> Malay
	{{'b', 'v', 'u', 0}, {'M', 'L', 'Y', ' '}}, // Bukit Malay -> Malay
	{{'b', 'w', 'e', 0}, {'K', 'R', 'N', ' '}}, // Bwe Karen -> Karen
	{{'b', 'x', 'k', 0}, {'L', 'U', 'H', ' '}}, // Bukusu -> Luyia
	{{'b', 'x', 'o', 0}, {'C', 'P', 'P', ' '}}, // Barikanchi -> Creoles
	{{'b', 'x', 'p', 0}, {'B', 'T', 'I', ' '}}, // Bebil -> Beti
	{{'b', 'x', 'r', 0}, {'R', 'B', 'U', ' '}}, // Russia Buriat -> Russian Buriat
	{{'b', 'y', 'n', 0}, {'B', 'I', 'L', ' '}}, // Bilin -> Bilen
	{{'b', 'y', 'v', 0}, {'B', 'Y', 'V', ' '}}, // Medumba
	{{'b', 'y', 'v', 0}, {'B', 'M', 'L', ' '}}, // Medumba -> Bamileke
	{{'b', 'z', 'c', 0}, {'M', 'L', 'G', ' '}}, // Southern Betsimisaraka Malagasy -> Malagasy
	{{'b', 'z', 'j', 0}, {'C', 'P', 'P', ' '}}, // Belize Kriol English -> Creoles
	{{'b', 'z', 'k', 0}, {'C', 'P', 'P', ' '}}, // Nicaragua Creole English -> Creoles
	{{'c', 'a', 0, 0}, {'C', 'A', 'T', ' '}}, // Catalan
	{{'c', 'a', 'a', 0}, {'M', 'Y', 'N', ' '}}, // Chortí -> Mayan
	{{'c', 'a', 'c', 0}, {'M', 'Y', 'N', ' '}}, // Chuj -> Mayan
	{{'c', 'a', 'f', 0}, {'C', 'R', 'R', ' '}}, // Southern Carrier -> Carrier
	{{'c', 'a', 'f', 0}, {'A', 'T', 'H', ' '}}, // Southern Carrier -> Athapaskan
	{{'c', 'a', 'k', 0}, {'C', 'A', 'K', ' '}}, // Kaqchikel
	{{'c', 'a', 'k', 0}, {'M', 'Y', 'N', ' '}}, // Kaqchikel -> Mayan
	// {{'c', 'a', 'y', 0}, {'C', 'A', 'Y', ' '}}, // Cayuga
	// {{'c', 'b', 'g', 0}, {'C', 'B', 'G', ' '}}, // Chimila
	{{'c', 'b', 'k', 0}, {'C', 'B', 'K', ' '}}, // Chavacano -> Zamboanga Chavacano
	{{'c', 'b', 'k', 0}, {'C', 'P', 'P', ' '}}, // Chavacano -> Creoles
	{{'c', 'b', 'l', 0}, {'Q', 'I', 'N', ' '}}, // Bualkhaw Chin -> Chin
	{{'c', 'c', 'l', 0}, {'C', 'P', 'P', ' '}}, // Cutchi-Swahili -> Creoles
	{{'c', 'c', 'm', 0}, {'C', 'P', 'P', ' '}}, // Malaccan Creole Malay -> Creoles
	{{'c', 'c', 'o', 0}, {'C', 'C', 'H', 'N'}}, // Comaltepec Chinantec -> Chinantec
	{{'c', 'c', 'q', 0}, {'A', 'R', 'K', ' '}}, // Chaungtha (retired code) -> Rakhine
	{{'c', 'd', 'o', 0}, {'Z', 'H', 'S', ' '}}, // Min Dong Chinese -> Chinese, Simplified
	{{'c', 'e', 0, 0}, {'C', 'H', 'E', ' '}}, // Chechen
	// {{'c', 'e', 'b', 0}, {'C', 'E', 'B', ' '}}, // Cebuano
	{{'c', 'e', 'k', 0}, {'Q', 'I', 'N', ' '}}, // Eastern Khumi Chin -> Chin
	{{'c', 'e', 'y', 0}, {'Q', 'I', 'N', ' '}}, // Laoktu Chin -> Chin
	{{'c', 'f', 'm', 0}, {'H', 'A', 'L', ' '}}, // Halam (Falam Chin)
	{{'c', 'f', 'm', 0}, {'Q', 'I', 'N', ' '}}, // Falam Chin -> Chin
	// {{'c', 'g', 'g', 0}, {'C', 'G', 'G', ' '}}, // Chiga
	{{'c', 'h', 0, 0}, {'C', 'H', 'A', ' '}}, // Chamorro
	{{'c', 'h', 'f', 0}, {'M', 'Y', 'N', ' '}}, // Tabasco Chontal -> Mayan
	{{'c', 'h', 'g', 0}, {0, 0, 0, 0}}, // Chagatai != Chaha Gurage
	{{'c', 'h', 'h', 0}, {0, 0, 0, 0}}, // Chinook != Chattisgarhi
	{{'c', 'h', 'j', 0}, {'C', 'C', 'H', 'N'}}, // Ojitlán Chinantec -> Chinantec
	{{'c', 'h', 'k', 0}, {'C', 'H', 'K', '0'}}, // Chuukese
	{{'c', 'h', 'm', 0}, {'H', 'M', 'A', ' '}}, // Mari (Russia) [macrolanguage] -> High Mari
	{{'c', 'h', 'm', 0}, {'L', 'M', 'A', ' '}}, // Mari (Russia) [macrolanguage] -> Low Mari
	{{'c', 'h', 'n', 0}, {'C', 'P', 'P', ' '}}, // Chinook jargon -> Creoles
	// {{'c', 'h', 'o', 0}, {'C', 'H', 'O', ' '}}, // Choctaw
	{{'c', 'h', 'p', 0}, {'C', 'H', 'P', ' '}}, // Chipewyan
	{{'c', 'h', 'p', 0}, {'S', 'A', 'Y', ' '}}, // Chipewyan -> Sayisi
	{{'c', 'h', 'p', 0}, {'A', 'T', 'H', ' '}}, // Chipewyan -> Athapaskan
	{{'c', 'h', 'q', 0}, {'C', 'C', 'H', 'N'}}, // Quiotepec Chinantec -> Chinantec
	// {{'c', 'h', 'r', 0}, {'C', 'H', 'R', ' '}}, // Cherokee
	// {{'c', 'h', 'y', 0}, {'C', 'H', 'Y', ' '}}, // Cheyenne
	{{'c', 'h', 'z', 0}, {'C', 'C', 'H', 'N'}}, // Ozumacín Chinantec -> Chinantec
	{{'c', 'i', 'w', 0}, {'O', 'J', 'B', ' '}}, // Chippewa -> Ojibway
	// {{'c', 'j', 'a', 0}, {'C', 'J', 'A', ' '}}, // Western Cham
	// {{'c', 'j', 'm', 0}, {'C', 'J', 'M', ' '}}, // Eastern Cham
	{{'c', 'j', 'y', 0}, {'Z', 'H', 'S', ' '}}, // Jinyu Chinese -> Chinese, Simplified
	{{'c', 'k', 'a', 0}, {'Q', 'I', 'N', ' '}}, // Khumi Awa Chin (retired code) -> Chin
	{{'c', 'k', 'b', 0}, {'K', 'U', 'R', ' '}}, // Central Kurdish -> Kurdish
	{{'c', 'k', 'n', 0}, {'Q', 'I', 'N', ' '}}, // Kaang Chin -> Chin
	{{'c', 'k', 's', 0}, {'C', 'P', 'P', ' '}}, // Tayo -> Creoles
	{{'c', 'k', 't', 0}, {'C', 'H', 'K', ' '}}, // Chukot -> Chukchi
	{{'c', 'k', 'z', 0}, {'M', 'Y', 'N', ' '}}, // Cakchiquel-Quiché Mixed Language -> Mayan
	{{'c', 'l', 'c', 0}, {'A', 'T', 'H', ' '}}, // Chilcotin -> Athapaskan
	{{'c', 'l', 'd', 0}, {'S', 'Y', 'R', ' '}}, // Chaldean Neo-Aramaic -> Syriac
	{{'c', 'l', 'e', 0}, {'C', 'C', 'H', 'N'}}, // Lealao Chinantec -> Chinantec
	{{'c', 'l', 'j', 0}, {'Q', 'I', 'N', ' '}}, // Laitu Chin -> Chin
	{{'c', 'l', 's', 0}, {'S', 'A', 'N', ' '}}, // Classical Sanskrit -> Sanskrit
	{{'c', 'l', 't', 0}, {'Q', 'I', 'N', ' '}}, // Lautu Chin -> Chin
	// {{'c', 'm', 'i', 0}, {'C', 'M', 'I', ' '}}, // Emberá-Chamí
	{{'c', 'm', 'n', 0}, {'Z', 'H', 'S', ' '}}, // Mandarin Chinese -> Chinese, Simplified
	{{'c', 'm', 'r', 0}, {'Q', 'I', 'N', ' '}}, // Mro-Khimi Chin -> Chin
	{{'c', 'n', 'b', 0}, {'Q', 'I', 'N', ' '}}, // Chinbon Chin -> Chin
	{{'c', 'n', 'h', 0}, {'Q', 'I', 'N', ' '}}, // Hakha Chin -> Chin
	{{'c', 'n', 'k', 0}, {'Q', 'I', 'N', ' '}}, // Khumi Chin -> Chin
	{{'c', 'n', 'l', 0}, {'C', 'C', 'H', 'N'}}, // Lalana Chinantec -> Chinantec
	{{'c', 'n', 'p', 0}, {'Z', 'H', 'S', ' '}}, // Northern Ping Chinese -> Chinese, Simplified
	{{'c', 'n', 'r', 0}, {'S', 'R', 'B', ' '}}, // Montenegrin -> Serbian
	{{'c', 'n', 't', 0}, {'C', 'C', 'H', 'N'}}, // Tepetotutla Chinantec -> Chinantec
	{{'c', 'n', 'u', 0}, {'B', 'B', 'R', ' '}}, // Chenoua -> Berber
	{{'c', 'n', 'w', 0}, {'Q', 'I', 'N', ' '}}, // Ngawn Chin -> Chin
	{{'c', 'o', 0, 0}, {'C', 'O', 'S', ' '}}, // Corsican
	{{'c', 'o', 'a', 0}, {'M', 'L', 'Y', ' '}}, // Cocos Islands Malay -> Malay
	{{'c', 'o', 'b', 0}, {'M', 'Y', 'N', ' '}}, // Chicomuceltec -> Mayan
	// {{'c', 'o', 'o', 0}, {'C', 'O', 'O', ' '}}, // Comox
	// {{'c', 'o', 'p', 0}, {'C', 'O', 'P', ' '}}, // Coptic
	{{'c', 'o', 'q', 0}, {'A', 'T', 'H', ' '}}, // Coquille -> Athapaskan
	{{'c', 'p', 'a', 0}, {'C', 'C', 'H', 'N'}}, // Palantla Chinantec -> Chinantec
	{{'c', 'p', 'e', 0}, {'C', 'P', 'P', ' '}}, // English-based creoles and pidgins [collection] -> Creoles
	{{'c', 'p', 'f', 0}, {'C', 'P', 'P', ' '}}, // French-based creoles and pidgins [collection] -> Creoles
	{{'c', 'p', 'i', 0}, {'C', 'P', 'P', ' '}}, // Chinese Pidgin English -> Creoles
	// {{'c', 'p', 'p', 0}, {'C', 'P', 'P', ' '}}, // Portuguese-based creoles and pidgins [collection] -> Creoles
	{{'c', 'p', 'x', 0}, {'Z', 'H', 'S', ' '}}, // Pu-Xian Chinese -> Chinese, Simplified
	{{'c', 'q', 'd', 0}, {'H', 'M', 'N', ' '}}, // Chuanqiandian Cluster Miao -> Hmong
	{{'c', 'q', 'u', 0}, {'Q', 'U', 'H', ' '}}, // Chilean Quechua (retired code) -> Quechua (Bolivia)
	{{'c', 'q', 'u', 0}, {'Q', 'U', 'Z', ' '}}, // Chilean Quechua (retired code) -> Quechua
	{{'c', 'r', 0, 0}, {'C', 'R', 'E', ' '}}, // Cree [macrolanguage]
	{{'c', 'r', 'h', 0}, {'C', 'R', 'T', ' '}}, // Crimean Tatar
	{{'c', 'r', 'i', 0}, {'C', 'P', 'P', ' '}}, // Sãotomense -> Creoles
	{{'c', 'r', 'j', 0}, {'E', 'C', 'R', ' '}}, // Southern East Cree -> Eastern Cree
	{{'c', 'r', 'j', 0}, {'Y', 'C', 'R', ' '}}, // Southern East Cree -> Y-Cree
	{{'c', 'r', 'j', 0}, {'C', 'R', 'E', ' '}}, // Southern East Cree -> Cree
	{{'c', 'r', 'k', 0}, {'W', 'C', 'R', ' '}}, // Plains Cree -> West-Cree
	{{'c', 'r', 'k', 0}, {'Y', 'C', 'R', ' '}}, // Plains Cree -> Y-Cree
	{{'c', 'r', 'k', 0}, {'C', 'R', 'E', ' '}}, // Plains Cree -> Cree
	{{'c', 'r', 'l', 0}, {'E', 'C', 'R', ' '}}, // Northern East Cree -> Eastern Cree
	{{'c', 'r', 'l', 0}, {'Y', 'C', 'R', ' '}}, // Northern East Cree -> Y-Cree
	{{'c', 'r', 'l', 0}, {'C', 'R', 'E', ' '}}, // Northern East Cree -> Cree
	{{'c', 'r', 'm', 0}, {'M', 'C', 'R', ' '}}, // Moose Cree
	{{'c', 'r', 'm', 0}, {'L', 'C', 'R', ' '}}, // Moose Cree -> L-Cree
	{{'c', 'r', 'm', 0}, {'C', 'R', 'E', ' '}}, // Moose Cree -> Cree
	{{'c', 'r', 'p', 0}, {'C', 'P', 'P', ' '}}, // Creoles and pidgins [collection] -> Creoles
	{{'c', 'r', 'r', 0}, {0, 0, 0, 0}}, // Carolina Algonquian != Carrier
	{{'c', 'r', 's', 0}, {'C', 'P', 'P', ' '}}, // Seselwa Creole French -> Creoles
	{{'c', 'r', 't', 0}, {0, 0, 0, 0}}, // Iyojwa'ja Chorote != Crimean Tatar
	{{'c', 'r', 'x', 0}, {'C', 'R', 'R', ' '}}, // Carrier
	{{'c', 'r', 'x', 0}, {'A', 'T', 'H', ' '}}, // Carrier -> Athapaskan
	{{'c', 's', 0, 0}, {'C', 'S', 'Y', ' '}}, // Czech
	{{'c', 's', 'a', 0}, {'C', 'C', 'H', 'N'}}, // Chiltepec Chinantec -> Chinantec
	// {{'c', 's', 'b', 0}, {'C', 'S', 'B', ' '}}, // Kashubian
	{{'c', 's', 'h', 0}, {'Q', 'I', 'N', ' '}}, // Asho Chin -> Chin
	{{'c', 's', 'j', 0}, {'Q', 'I', 'N', ' '}}, // Songlai Chin -> Chin
	{{'c', 's', 'l', 0}, {0, 0, 0, 0}}, // Chinese Sign Language != Church Slavonic
	{{'c', 's', 'o', 0}, {'C', 'C', 'H', 'N'}}, // Sochiapam Chinantec -> Chinantec
	{{'c', 's', 'p', 0}, {'Z', 'H', 'S', ' '}}, // Southern Ping Chinese -> Chinese, Simplified
	{{'c', 's', 'v', 0}, {'Q', 'I', 'N', ' '}}, // Sumtu Chin -> Chin
	{{'c', 's', 'w', 0}, {'N', 'C', 'R', ' '}}, // Swampy Cree -> N-Cree
	{{'c', 's', 'w', 0}, {'N', 'H', 'C', ' '}}, // Swampy Cree -> Norway House Cree
	{{'c', 's', 'w', 0}, {'C', 'R', 'E', ' '}}, // Swampy Cree -> Cree
	{{'c', 's', 'y', 0}, {'Q', 'I', 'N', ' '}}, // Siyin Chin -> Chin
	{{'c', 't', 'c', 0}, {'A', 'T', 'H', ' '}}, // Chetco -> Athapaskan
	{{'c', 't', 'd', 0}, {'Q', 'I', 'N', ' '}}, // Tedim Chin -> Chin
	{{'c', 't', 'e', 0}, {'C', 'C', 'H', 'N'}}, // Tepinapa Chinantec -> Chinantec
	// {{'c', 't', 'g', 0}, {'C', 'T', 'G', ' '}}, // Chittagonian
	{{'c', 't', 'h', 0}, {'Q', 'I', 'N', ' '}}, // Thaiphum Chin -> Chin
	{{'c', 't', 'l', 0}, {'C', 'C', 'H', 'N'}}, // Tlacoatzintepec Chinantec -> Chinantec
	// {{'c', 't', 'o', 0}, {'C', 'T', 'O', ' '}}, // Emberá-Catío
	{{'c', 't', 's', 0}, {'B', 'I', 'K', ' '}}, // Northern Catanduanes Bikol -> Bikol
	// {{'c', 't', 't', 0}, {'C', 'T', 'T', ' '}}, // Wayanad Chetti
	{{'c', 't', 'u', 0}, {'M', 'Y', 'N', ' '}}, // Chol -> Mayan
	{{'c', 'u', 0, 0}, {'C', 'S', 'L', ' '}}, // Church Slavonic
	{{'c', 'u', 'c', 0}, {'C', 'C', 'H', 'N'}}, // Usila Chinantec -> Chinantec
	// {{'c', 'u', 'k', 0}, {'C', 'U', 'K', ' '}}, // San Blas Kuna
	{{'c', 'v', 0, 0}, {'C', 'H', 'U', ' '}}, // Chuvash
	{{'c', 'v', 'n', 0}, {'C', 'C', 'H', 'N'}}, // Valle Nacional Chinantec -> Chinantec
	{{'c', 'w', 'd', 0}, {'D', 'C', 'R', ' '}}, // Woods Cree
	{{'c', 'w', 'd', 0}, {'T', 'C', 'R', ' '}}, // Woods Cree -> TH-Cree
	{{'c', 'w', 'd', 0}, {'C', 'R', 'E', ' '}}, // Woods Cree -> Cree
	{{'c', 'y', 0, 0}, {'W', 'E', 'L', ' '}}, // Welsh
	{{'c', 'z', 'h', 0}, {'Z', 'H', 'S', ' '}}, // Huizhou Chinese -> Chinese, Simplified
	{{'c', 'z', 'o', 0}, {'Z', 'H', 'S', ' '}}, // Min Zhong Chinese -> Chinese, Simplified
	{{'c', 'z', 't', 0}, {'Q', 'I', 'N', ' '}}, // Zotung Chin -> Chin
	{{'d', 'a', 0, 0}, {'D', 'A', 'N', ' '}}, // Danish
	// {{'d', 'a', 'g', 0}, {'D', 'A', 'G', ' '}}, // Dagbani
	{{'d', 'a', 'o', 0}, {'Q', 'I', 'N', ' '}}, // Daai Chin -> Chin
	{{'d', 'a', 'p', 0}, {'N', 'I', 'S', ' '}}, // Nisi (India) (retired code)
	// {{'d', 'a', 'r', 0}, {'D', 'A', 'R', ' '}}, // Dargwa
	// {{'d', 'a', 'x', 0}, {'D', 'A', 'X', ' '}}, // Dayi
	{{'d', 'c', 'r', 0}, {'C', 'P', 'P', ' '}}, // Negerhollands -> Creoles
	{{'d', 'e', 0, 0}, {'D', 'E', 'U', ' '}}, // German
	{{'d', 'e', 'n', 0}, {'S', 'L', 'A', ' '}}, // Slavey [macrolanguage]
	{{'d', 'e', 'n', 0}, {'A', 'T', 'H', ' '}}, // Slavey [macrolanguage] -> Athapaskan
	{{'d', 'e', 'p', 0}, {'C', 'P', 'P', ' '}}, // Pidgin Delaware -> Creoles
	{{'d', 'g', 'o', 0}, {'D', 'G', 'O', ' '}}, // Dogri (individual language)
	{{'d', 'g', 'o', 0}, {'D', 'G', 'R', ' '}}, // Dogri (macrolanguage)
	{{'d', 'g', 'r', 0}, {'A', 'T', 'H', ' '}}, // Tlicho -> Athapaskan
	{{'d', 'h', 'd', 0}, {'M', 'A', 'W', ' '}}, // Dhundari -> Marwari
	// {{'d', 'h', 'g', 0}, {'D', 'H', 'G', ' '}}, // Dhangu
	{{'d', 'h', 'v', 0}, {0, 0, 0, 0}}, // Dehu != Divehi (Dhivehi, Maldivian) (deprecated)
	{{'d', 'i', 'b', 0}, {'D', 'N', 'K', ' '}}, // South Central Dinka -> Dinka
	{{'d', 'i', 'k', 0}, {'D', 'N', 'K', ' '}}, // Southwestern Dinka -> Dinka
	{{'d', 'i', 'n', 0}, {'D', 'N', 'K', ' '}}, // Dinka [macrolanguage]
	{{'d', 'i', 'p', 0}, {'D', 'N', 'K', ' '}}, // Northeastern Dinka -> Dinka
	{{'d', 'i', 'q', 0}, {'D', 'I', 'Q', ' '}}, // Dimli
	{{'d', 'i', 'q', 0}, {'Z', 'Z', 'A', ' '}}, // Dimli -> Zazaki
	{{'d', 'i', 'w', 0}, {'D', 'N', 'K', ' '}}, // Northwestern Dinka -> Dinka
	{{'d', 'j', 'e', 0}, {'D', 'J', 'R', ' '}}, // Zarma
	{{'d', 'j', 'k', 0}, {'C', 'P', 'P', ' '}}, // Eastern Maroon Creole -> Creoles
	{{'d', 'j', 'r', 0}, {'D', 'J', 'R', '0'}}, // Djambarrpuyngu
	{{'d', 'k', 's', 0}, {'D', 'N', 'K', ' '}}, // Southeastern Dinka -> Dinka
	{{'d', 'n', 'g', 0}, {'D', 'U', 'N', ' '}}, // Dungan
	// {{'d', 'n', 'j', 0}, {'D', 'N', 'J', ' '}}, // Dan
	{{'d', 'n', 'k', 0}, {0, 0, 0, 0}}, // Dengka != Dinka
	{{'d', 'o', 'i', 0}, {'D', 'G', 'R', ' '}}, // Dogri (macrolanguage) [macrolanguage]
	{{'d', 'r', 'h', 0}, {'M', 'N', 'G', ' '}}, // Darkhat (retired code) -> Mongolian
	{{'d', 'r', 'i', 0}, {0, 0, 0, 0}}, // C'Lela != Dari
	{{'d', 'r', 'w', 0}, {'D', 'R', 'I', ' '}}, // Darwazi (retired code) -> Dari
	{{'d', 'r', 'w', 0}, {'F', 'A', 'R', ' '}}, // Darwazi (retired code) -> Persian
	{{'d', 's', 'b', 0}, {'L', 'S', 'B', ' '}}, // Lower Sorbian
	{{'d', 't', 'y', 0}, {'N', 'E', 'P', ' '}}, // Dotyali -> Nepali
	// {{'d', 'u', 'j', 0}, {'D', 'U', 'J', ' '}}, // Dhuwal (retired code)
	{{'d', 'u', 'n', 0}, {0, 0, 0, 0}}, // Dusun Deyah != Dungan
	{{'d', 'u', 'p', 0}, {'M', 'L', 'Y', ' '}}, // Duano -> Malay
	{{'d', 'v', 0, 0}, {'D', 'I', 'V', ' '}}, // Divehi (Dhivehi, Maldivian)
	{{'d', 'v', 0, 0}, {'D', 'H', 'V', ' '}}, // Divehi (Dhivehi, Maldivian) (deprecated)
	{{'d', 'w', 'k', 0}, {'K', 'U', 'I', ' '}}, // Dawik Kui -> Kui
	{{'d', 'w', 'u', 0}, {'D', 'U', 'J', ' '}}, // Dhuwal
	{{'d', 'w', 'y', 0}, {'D', 'U', 'J', ' '}}, // Dhuwaya -> Dhuwal
	{{'d', 'y', 'u', 0}, {'J', 'U', 'L', ' '}}, // Dyula -> Jula
	{{'d', 'z', 0, 0}, {'D', 'Z', 'N', ' '}}, // Dzongkha
	{{'d', 'z', 'n', 0}, {0, 0, 0, 0}}, // Dzando != Dzongkha
	{{'e', 'c', 'r', 0}, {0, 0, 0, 0}}, // Eteocretan != Eastern Cree
	{{'e', 'e', 0, 0}, {'E', 'W', 'E', ' '}}, // Ewe
	// {{'e', 'f', 'i', 0}, {'E', 'F', 'I', ' '}}, // Efik
	{{'e', 'k', 'k', 0}, {'E', 'T', 'I', ' '}}, // Standard Estonian -> Estonian
	{{'e', 'k', 'y', 0}, {'K', 'R', 'N', ' '}}, // Eastern Kayah -> Karen
	{{'e', 'l', 0, 0}, {'E', 'L', 'L', ' '}}, // Modern Greek (1453-) -> Greek
	{{'e', 'm', 'k', 0}, {'E', 'M', 'K', ' '}}, // Eastern Maninkakan
	{{'e', 'm', 'k', 0}, {'M', 'N', 'K', ' '}}, // Eastern Maninkakan -> Maninka
	// {{'e', 'm', 'p', 0}, {'E', 'M', 'P', ' '}}, // Northern Emberá
	{{'e', 'm', 'y', 0}, {'M', 'Y', 'N', ' '}}, // Epigraphic Mayan -> Mayan
	{{'e', 'n', 0, 0}, {'E', 'N', 'G', ' '}}, // English
	{{'e', 'n', 'b', 0}, {'K', 'A', 'L', ' '}}, // Markweeta -> Kalenjin
	{{'e', 'n', 'f', 0}, {'F', 'N', 'E', ' '}}, // Forest Enets
	{{'e', 'n', 'h', 0}, {'T', 'N', 'E', ' '}}, // Tundra Enets
	{{'e', 'o', 0, 0}, {'N', 'T', 'O', ' '}}, // Esperanto
	{{'e', 's', 0, 0}, {'E', 'S', 'P', ' '}}, // Spanish
	{{'e', 's', 'g', 0}, {'G', 'O', 'N', ' '}}, // Aheri Gondi -> Gondi
	{{'e', 's', 'i', 0}, {'I', 'P', 'K', ' '}}, // North Alaskan Inupiatun -> Inupiat
	{{'e', 's', 'k', 0}, {'I', 'P', 'K', ' '}}, // Northwest Alaska Inupiatun -> Inupiat
	// {{'e', 's', 'u', 0}, {'E', 'S', 'U', ' '}}, // Central Yupik
	{{'e', 't', 0, 0}, {'E', 'T', 'I', ' '}}, // Estonian [macrolanguage]
	{{'e', 't', 'o', 0}, {'B', 'T', 'I', ' '}}, // Eton (Cameroon) -> Beti
	{{'e', 'u', 0, 0}, {'E', 'U', 'Q', ' '}}, // Basque
	{{'e', 'u', 'q', 0}, {0, 0, 0, 0}}, // Basque [collection] != Basque
	{{'e', 'v', 'e', 0}, {'E', 'V', 'N', ' '}}, // Even
	{{'e', 'v', 'n', 0}, {'E', 'V', 'K', ' '}}, // Evenki
	{{'e', 'w', 'o', 0}, {'B', 'T', 'I', ' '}}, // Ewondo -> Beti
	{{'e', 'y', 'o', 0}, {'K', 'A', 'L', ' '}}, // Keiyo -> Kalenjin
	{{'f', 'a', 0, 0}, {'F', 'A', 'R', ' '}}, // Persian [macrolanguage]
	{{'f', 'a', 'b', 0}, {'C', 'P', 'P', ' '}}, // Fa d'Ambu -> Creoles
	{{'f', 'a', 'n', 0}, {'F', 'A', 'N', '0'}}, // Fang (Equatorial Guinea)
	{{'f', 'a', 'n', 0}, {'B', 'T', 'I', ' '}}, // Fang (Equatorial Guinea) -> Beti
	{{'f', 'a', 'r', 0}, {0, 0, 0, 0}}, // Fataleka != Persian
	{{'f', 'a', 't', 0}, {'F', 'A', 'T', ' '}}, // Fanti
	{{'f', 'a', 't', 0}, {'A', 'K', 'A', ' '}}, // Fanti -> Akan
	{{'f', 'b', 'l', 0}, {'B', 'I', 'K', ' '}}, // West Albay Bikol -> Bikol
	{{'f', 'f', 0, 0}, {'F', 'U', 'L', ' '}}, // Fulah [macrolanguage]
	{{'f', 'f', 'm', 0}, {'F', 'U', 'L', ' '}}, // Maasina Fulfulde -> Fulah
	{{'f', 'i', 0, 0}, {'F', 'I', 'N', ' '}}, // Finnish
	{{'f', 'i', 'l', 0}, {'P', 'I', 'L', ' '}}, // Filipino
	{{'f', 'j', 0, 0}, {'F', 'J', 'I', ' '}}, // Fijian
	{{'f', 'l', 'm', 0}, {'H', 'A', 'L', ' '}}, // Halam (Falam Chin) (retired code)
	{{'f', 'l', 'm', 0}, {'Q', 'I', 'N', ' '}}, // Falam Chin (retired code) -> Chin
	{{'f', 'm', 'p', 0}, {'F', 'M', 'P', ' '}}, // Fe’fe’
	{{'f', 'm', 'p', 0}, {'B', 'M', 'L', ' '}}, // Fe'fe' -> Bamileke
	{{'f', 'n', 'g', 0}, {'C', 'P', 'P', ' '}}, // Fanagalo -> Creoles
	{{'f', 'o', 0, 0}, {'F', 'O', 'S', ' '}}, // Faroese
	// {{'f', 'o', 'n', 0}, {'F', 'O', 'N', ' '}}, // Fon
	{{'f', 'o', 's', 0}, {0, 0, 0, 0}}, // Siraya != Faroese
	{{'f', 'p', 'e', 0}, {'C', 'P', 'P', ' '}}, // Fernando Po Creole English -> Creoles
	{{'f', 'r', 0, 0}, {'F', 'R', 'A', ' '}}, // French
	// {{'f', 'r', 'c', 0}, {'F', 'R', 'C', ' '}}, // Cajun French
	// {{'f', 'r', 'p', 0}, {'F', 'R', 'P', ' '}}, // Arpitan
	{{'f', 'u', 'b', 0}, {'F', 'U', 'L', ' '}}, // Adamawa Fulfulde -> Fulah
	{{'f', 'u', 'c', 0}, {'F', 'U', 'L', ' '}}, // Pulaar -> Fulah
	{{'f', 'u', 'e', 0}, {'F', 'U', 'L', ' '}}, // Borgu Fulfulde -> Fulah
	{{'f', 'u', 'f', 0}, {'F', 'T', 'A', ' '}}, // Pular -> Futa
	{{'f', 'u', 'f', 0}, {'F', 'U', 'L', ' '}}, // Pular -> Fulah
	{{'f', 'u', 'h', 0}, {'F', 'U', 'L', ' '}}, // Western Niger Fulfulde -> Fulah
	{{'f', 'u', 'i', 0}, {'F', 'U', 'L', ' '}}, // Bagirmi Fulfulde -> Fulah
	{{'f', 'u', 'q', 0}, {'F', 'U', 'L', ' '}}, // Central-Eastern Niger Fulfulde -> Fulah
	{{'f', 'u', 'r', 0}, {'F', 'R', 'L', ' '}}, // Friulian
	{{'f', 'u', 'v', 0}, {'F', 'U', 'V', ' '}}, // Nigerian Fulfulde
	{{'f', 'u', 'v', 0}, {'F', 'U', 'L', ' '}}, // Nigerian Fulfulde -> Fulah
	{{'f', 'y', 0, 0}, {'F', 'R', 'I', ' '}}, // Western Frisian -> Frisian
	{{'g', 'a', 0, 0}, {'I', 'R', 'I', ' '}}, // Irish
	{{'g', 'a', 0, 0}, {'I', 'R', 'T', ' '}}, // Irish -> Irish Traditional
	{{'g', 'a', 'a', 0}, {'G', 'A', 'D', ' '}}, // Ga
	{{'g', 'a', 'c', 0}, {'C', 'P', 'P', ' '}}, // Mixed Great Andamanese -> Creoles
	{{'g', 'a', 'd', 0}, {0, 0, 0, 0}}, // Gaddang != Ga
	{{'g', 'a', 'e', 0}, {0, 0, 0, 0}}, // Guarequena != Scottish Gaelic
	// {{'g', 'a', 'g', 0}, {'G', 'A', 'G', ' '}}, // Gagauz
	{{'g', 'a', 'l', 0}, {0, 0, 0, 0}}, // Galolen != Galician
	{{'g', 'a', 'n', 0}, {'Z', 'H', 'S', ' '}}, // Gan Chinese -> Chinese, Simplified
	{{'g', 'a', 'r', 0}, {0, 0, 0, 0}}, // Galeya != Garshuni
	{{'g', 'a', 'w', 0}, {0, 0, 0, 0}}, // Nobonob != Garhwali
	{{'g', 'a', 'x', 0}, {'O', 'R', 'O', ' '}}, // Borana-Arsi-Guji Oromo -> Oromo
	{{'g', 'a', 'z', 0}, {'O', 'R', 'O', ' '}}, // West Central Oromo -> Oromo
	{{'g', 'b', 'm', 0}, {'G', 'A', 'W', ' '}}, // Garhwali
	{{'g', 'c', 'e', 0}, {'A', 'T', 'H', ' '}}, // Galice -> Athapaskan
	{{'g', 'c', 'f', 0}, {'C', 'P', 'P', ' '}}, // Guadeloupean Creole French -> Creoles
	{{'g', 'c', 'l', 0}, {'C', 'P', 'P', ' '}}, // Grenadian Creole English -> Creoles
	{{'g', 'c', 'r', 0}, {'C', 'P', 'P', ' '}}, // Guianese Creole French -> Creoles
	{{'g', 'd', 0, 0}, {'G', 'A', 'E', ' '}}, // Scottish Gaelic
	{{'g', 'd', 'a', 0}, {'R', 'A', 'J', ' '}}, // Gade Lohar -> Rajasthani
	// {{'g', 'e', 'z', 0}, {'G', 'E', 'Z', ' '}}, // Geez
	{{'g', 'g', 'o', 0}, {'G', 'O', 'N', ' '}}, // Southern Gondi (retired code) -> Gondi
	{{'g', 'h', 'a', 0}, {'B', 'B', 'R', ' '}}, // Ghadamès -> Berber
	{{'g', 'h', 'c', 0}, {'I', 'R', 'T', ' '}}, // Hiberno-Scottish Gaelic -> Irish Traditional
	{{'g', 'h', 'k', 0}, {'K', 'R', 'N', ' '}}, // Geko Karen -> Karen
	{{'g', 'h', 'o', 0}, {'B', 'B', 'R', ' '}}, // Ghomara -> Berber
	{{'g', 'i', 'b', 0}, {'C', 'P', 'P', ' '}}, // Gibanawa -> Creoles
	// {{'g', 'i', 'h', 0}, {'G', 'I', 'H', ' '}}, // Githabul
	{{'g', 'i', 'l', 0}, {'G', 'I', 'L', '0'}}, // Kiribati (Gilbertese)
	{{'g', 'j', 'u', 0}, {'R', 'A', 'J', ' '}}, // Gujari -> Rajasthani
	{{'g', 'k', 'p', 0}, {'G', 'K', 'P', ' '}}, // Guinea Kpelle -> Kpelle (Guinea)
	{{'g', 'k', 'p', 0}, {'K', 'P', 'L', ' '}}, // Guinea Kpelle -> Kpelle
	{{'g', 'l', 0, 0}, {'G', 'A', 'L', ' '}}, // Galician
	{{'g', 'l', 'd', 0}, {'N', 'A', 'N', ' '}}, // Nanai
	// {{'g', 'l', 'k', 0}, {'G', 'L', 'K', ' '}}, // Gilaki
	{{'g', 'm', 'z', 0}, {0, 0, 0, 0}}, // Mgbolizhia != Gumuz
	{{'g', 'n', 0, 0}, {'G', 'U', 'A', ' '}}, // Guarani [macrolanguage]
	{{'g', 'n', 'b', 0}, {'Q', 'I', 'N', ' '}}, // Gangte -> Chin
	// {{'g', 'n', 'n', 0}, {'G', 'N', 'N', ' '}}, // Gumatj
	{{'g', 'n', 'o', 0}, {'G', 'O', 'N', ' '}}, // Northern Gondi -> Gondi
	{{'g', 'n', 'w', 0}, {'G', 'U', 'A', ' '}}, // Western Bolivian Guaraní -> Guarani
	// {{'g', 'o', 'g', 0}, {'G', 'O', 'G', ' '}}, // Gogo
	{{'g', 'o', 'm', 0}, {'K', 'O', 'K', ' '}}, // Goan Konkani -> Konkani
	// {{'g', 'o', 'n', 0}, {'G', 'O', 'N', ' '}}, // Gondi [macrolanguage]
	{{'g', 'o', 'q', 0}, {'C', 'P', 'P', ' '}}, // Gorap -> Creoles
	{{'g', 'o', 'x', 0}, {'B', 'A', 'D', '0'}}, // Gobu -> Banda
	{{'g', 'p', 'e', 0}, {'C', 'P', 'P', ' '}}, // Ghanaian Pidgin English -> Creoles
	{{'g', 'r', 'o', 0}, {0, 0, 0, 0}}, // Groma != Garo
	{{'g', 'r', 'r', 0}, {'B', 'B', 'R', ' '}}, // Taznatit -> Berber
	{{'g', 'r', 't', 0}, {'G', 'R', 'O', ' '}}, // Garo
	{{'g', 'r', 'u', 0}, {'S', 'O', 'G', ' '}}, // Kistane -> Sodo Gurage
	{{'g', 's', 'w', 0}, {'A', 'L', 'S', ' '}}, // Alsatian
	{{'g', 'u', 0, 0}, {'G', 'U', 'J', ' '}}, // Gujarati
	{{'g', 'u', 'a', 0}, {0, 0, 0, 0}}, // Shiki != Guarani
	// {{'g', 'u', 'c', 0}, {'G', 'U', 'C', ' '}}, // Wayuu
	// {{'g', 'u', 'f', 0}, {'G', 'U', 'F', ' '}}, // Gupapuyngu
	{{'g', 'u', 'g', 0}, {'G', 'U', 'A', ' '}}, // Paraguayan Guaraní -> Guarani
	{{'g', 'u', 'i', 0}, {'G', 'U', 'A', ' '}}, // Eastern Bolivian Guaraní -> Guarani
	{{'g', 'u', 'k', 0}, {'G', 'M', 'Z', ' '}}, // Gumuz
	{{'g', 'u', 'l', 0}, {'C', 'P', 'P', ' '}}, // Sea Island Creole English -> Creoles
	{{'g', 'u', 'n', 0}, {'G', 'U', 'A', ' '}}, // Mbyá Guaraní -> Guarani
	// {{'g', 'u', 'z', 0}, {'G', 'U', 'Z', ' '}}, // Gusii
	{{'g', 'v', 0, 0}, {'M', 'N', 'X', ' '}}, // Manx
	{{'g', 'w', 'i', 0}, {'A', 'T', 'H', ' '}}, // Gwichʼin -> Athapaskan
	{{'g', 'y', 'n', 0}, {'C', 'P', 'P', ' '}}, // Guyanese Creole English -> Creoles
	{{'h', 'a', 0, 0}, {'H', 'A', 'U', ' '}}, // Hausa
	{{'h', 'a', 'a', 0}, {'A', 'T', 'H', ' '}}, // Hän -> Athapaskan
	{{'h', 'a', 'e', 0}, {'O', 'R', 'O', ' '}}, // Eastern Oromo -> Oromo
	{{'h', 'a', 'i', 0}, {'H', 'A', 'I', '0'}}, // Haida [macrolanguage]
	{{'h', 'a', 'k', 0}, {'Z', 'H', 'S', ' '}}, // Hakka Chinese -> Chinese, Simplified
	{{'h', 'a', 'l', 0}, {0, 0, 0, 0}}, // Halang != Halam (Falam Chin)
	{{'h', 'a', 'r', 0}, {'H', 'R', 'I', ' '}}, // Harari
	// {{'h', 'a', 'w', 0}, {'H', 'A', 'W', ' '}}, // Hawaiian
	{{'h', 'a', 'x', 0}, {'H', 'A', 'I', '0'}}, // Southern Haida -> Haida
	// {{'h', 'a', 'y', 0}, {'H', 'A', 'Y', ' '}}, // Haya
	// {{'h', 'a', 'z', 0}, {'H', 'A', 'Z', ' '}}, // Hazaragi
	{{'h', 'b', 'n', 0}, {0, 0, 0, 0}}, // Heiban != Hammer-Banna
	{{'h', 'c', 'a', 0}, {'C', 'P', 'P', ' '}}, // Andaman Creole Hindi -> Creoles
	{{'h', 'd', 'n', 0}, {'H', 'A', 'I', '0'}}, // Northern Haida -> Haida
	{{'h', 'e', 0, 0}, {'I', 'W', 'R', ' '}}, // Hebrew
	{{'h', 'e', 'a', 0}, {'H', 'M', 'N', ' '}}, // Northern Qiandong Miao -> Hmong
	// {{'h', 'e', 'i', 0}, {'H', 'E', 'I', ' '}}, // Heiltsuk
	{{'h', 'i', 0, 0}, {'H', 'I', 'N', ' '}}, // Hindi
	// {{'h', 'i', 'l', 0}, {'H', 'I', 'L', ' '}}, // Hiligaynon
	{{'h', 'j', 'i', 0}, {'M', 'L', 'Y', ' '}}, // Haji -> Malay
	{{'h', 'l', 't', 0}, {'Q', 'I', 'N', ' '}}, // Matu Chin -> Chin
	{{'h', 'm', 'a', 0}, {'H', 'M', 'N', ' '}}, // Southern Mashan Hmong -> Hmong
	{{'h', 'm', 'c', 0}, {'H', 'M', 'N', ' '}}, // Central Huishui Hmong -> Hmong
	{{'h', 'm', 'd', 0}, {'H', 'M', 'D', ' '}}, // Large Flowery Miao -> A-Hmao
	{{'h', 'm', 'd', 0}, {'H', 'M', 'N', ' '}}, // Large Flowery Miao -> Hmong
	{{'h', 'm', 'e', 0}, {'H', 'M', 'N', ' '}}, // Eastern Huishui Hmong -> Hmong
	{{'h', 'm', 'g', 0}, {'H', 'M', 'N', ' '}}, // Southwestern Guiyang Hmong -> Hmong
	{{'h', 'm', 'h', 0}, {'H', 'M', 'N', ' '}}, // Southwestern Huishui Hmong -> Hmong
	{{'h', 'm', 'i', 0}, {'H', 'M', 'N', ' '}}, // Northern Huishui Hmong -> Hmong
	{{'h', 'm', 'j', 0}, {'H', 'M', 'N', ' '}}, // Ge -> Hmong
	{{'h', 'm', 'l', 0}, {'H', 'M', 'N', ' '}}, // Luopohe Hmong -> Hmong
	{{'h', 'm', 'm', 0}, {'H', 'M', 'N', ' '}}, // Central Mashan Hmong -> Hmong
	// {{'h', 'm', 'n', 0}, {'H', 'M', 'N', ' '}}, // Hmong [macrolanguage]
	{{'h', 'm', 'p', 0}, {'H', 'M', 'N', ' '}}, // Northern Mashan Hmong -> Hmong
	{{'h', 'm', 'q', 0}, {'H', 'M', 'N', ' '}}, // Eastern Qiandong Miao -> Hmong
	{{'h', 'm', 'r', 0}, {'Q', 'I', 'N', ' '}}, // Hmar -> Chin
	{{'h', 'm', 's', 0}, {'H', 'M', 'N', ' '}}, // Southern Qiandong Miao -> Hmong
	{{'h', 'm', 'w', 0}, {'H', 'M', 'N', ' '}}, // Western Mashan Hmong -> Hmong
	{{'h', 'm', 'y', 0}, {'H', 'M', 'N', ' '}}, // Southern Guiyang Hmong -> Hmong
	{{'h', 'm', 'z', 0}, {'H', 'M', 'Z', ' '}}, // Hmong Shua -> Hmong Shuat
	{{'h', 'm', 'z', 0}, {'H', 'M', 'N', ' '}}, // Hmong Shua -> Hmong
	// {{'h', 'n', 'd', 0}, {'H', 'N', 'D', ' '}}, // Southern Hindko -> Hindko
	{{'h', 'n', 'e', 0}, {'C', 'H', 'H', ' '}}, // Chhattisgarhi -> Chattisgarhi
	{{'h', 'n', 'j', 0}, {'H', 'M', 'N', ' '}}, // Hmong Njua -> Hmong
	{{'h', 'n', 'm', 0}, {'Z', 'H', 'S', ' '}}, // Hainanese -> Chinese, Simplified
	{{'h', 'n', 'o', 0}, {'H', 'N', 'D', ' '}}, // Northern Hindko -> Hindko
	{{'h', 'o', 0, 0}, {'H', 'M', 'O', ' '}}, // Hiri Motu
	{{'h', 'o', 0, 0}, {'C', 'P', 'P', ' '}}, // Hiri Motu -> Creoles
	{{'h', 'o', 'c', 0}, {'H', 'O', ' ', ' '}}, // Ho
	{{'h', 'o', 'i', 0}, {'A', 'T', 'H', ' '}}, // Holikachuk -> Athapaskan
	{{'h', 'o', 'j', 0}, {'H', 'A', 'R', ' '}}, // Hadothi -> Harauti
	{{'h', 'o', 'j', 0}, {'R', 'A', 'J', ' '}}, // Hadothi -> Rajasthani
	{{'h', 'r', 0, 0}, {'H', 'R', 'V', ' '}}, // Croatian
	{{'h', 'r', 'a', 0}, {'Q', 'I', 'N', ' '}}, // Hrangkhol -> Chin
	{{'h', 'r', 'm', 0}, {'H', 'M', 'N', ' '}}, // Horned Miao -> Hmong
	{{'h', 's', 'b', 0}, {'U', 'S', 'B', ' '}}, // Upper Sorbian
	{{'h', 's', 'n', 0}, {'Z', 'H', 'S', ' '}}, // Xiang Chinese -> Chinese, Simplified
	{{'h', 't', 0, 0}, {'H', 'A', 'I', ' '}}, // Haitian (Haitian Creole)
	{{'h', 't', 0, 0}, {'C', 'P', 'P', ' '}}, // Haitian -> Creoles
	{{'h', 'u', 0, 0}, {'H', 'U', 'N', ' '}}, // Hungarian
	{{'h', 'u', 'j', 0}, {'H', 'M', 'N', ' '}}, // Northern Guiyang Hmong -> Hmong
	{{'h', 'u', 'p', 0}, {'A', 'T', 'H', ' '}}, // Hupa -> Athapaskan
	// {{'h', 'u', 'r', 0}, {'H', 'U', 'R', ' '}}, // Halkomelem
	{{'h', 'u', 's', 0}, {'M', 'Y', 'N', ' '}}, // Huastec -> Mayan
	{{'h', 'w', 'c', 0}, {'C', 'P', 'P', ' '}}, // Hawai'i Creole English -> Creoles
	{{'h', 'y', 0, 0}, {'H', 'Y', 'E', '0'}}, // Armenian -> Armenian East
	{{'h', 'y', 0, 0}, {'H', 'Y', 'E', ' '}}, // Armenian
	{{'h', 'y', 'w', 0}, {'H', 'Y', 'E', ' '}}, // Western Armenian -> Armenian
	{{'h', 'z', 0, 0}, {'H', 'E', 'R', ' '}}, // Herero
	{{'i', 'a', 0, 0}, {'I', 'N', 'A', ' '}}, // Interlingua (IALA)
	// {{'i', 'b', 'a', 0}, {'I', 'B', 'A', ' '}}, // Iban
	// {{'i', 'b', 'b', 0}, {'I', 'B', 'B', ' '}}, // Ibibio
	{{'i', 'b', 'y', 0}, {'I', 'J', 'O', ' '}}, // Ibani -> Ijo
	{{'i', 'c', 'r', 0}, {'C', 'P', 'P', ' '}}, // Islander Creole English -> Creoles
	{{'i', 'd', 0, 0}, {'I', 'N', 'D', ' '}}, // Indonesian
	{{'i', 'd', 0, 0}, {'M', 'L', 'Y', ' '}}, // Indonesian -> Malay
	{{'i', 'd', 'a', 0}, {'L', 'U', 'H', ' '}}, // Idakho-Isukha-Tiriki -> Luyia
	{{'i', 'd', 'b', 0}, {'C', 'P', 'P', ' '}}, // Indo-Portuguese -> Creoles
	{{'i', 'e', 0, 0}, {'I', 'L', 'E', ' '}}, // Interlingue
	{{'i', 'g', 0, 0}, {'I', 'B', 'O', ' '}}, // Igbo
	{{'i', 'g', 'b', 0}, {'E', 'B', 'I', ' '}}, // Ebira
	{{'i', 'h', 'b', 0}, {'C', 'P', 'P', ' '}}, // Iha Based Pidgin -> Creoles
	{{'i', 'i', 0, 0}, {'Y', 'I', 'M', ' '}}, // Sichuan Yi -> Yi Modern
	{{'i', 'j', 'c', 0}, {'I', 'J', 'O', ' '}}, // Izon -> Ijo
	{{'i', 'j', 'e', 0}, {'I', 'J', 'O', ' '}}, // Biseni -> Ijo
	{{'i', 'j', 'n', 0}, {'I', 'J', 'O', ' '}}, // Kalabari -> Ijo
	// {{'i', 'j', 'o', 0}, {'I', 'J', 'O', ' '}}, // Ijo [collection]
	{{'i', 'j', 's', 0}, {'I', 'J', 'O', ' '}}, // Southeast Ijo -> Ijo
	{{'i', 'k', 0, 0}, {'I', 'P', 'K', ' '}}, // Inupiaq [macrolanguage] -> Inupiat
	{{'i', 'k', 'e', 0}, {'I', 'N', 'U', ' '}}, // Eastern Canadian Inuktitut -> Inuktitut
	{{'i', 'k', 'e', 0}, {'I', 'N', 'U', 'K'}}, // Eastern Canadian Inuktitut -> Nunavik Inuktitut
	{{'i', 'k', 't', 0}, {'I', 'N', 'U', ' '}}, // Inuinnaqtun -> Inuktitut
	// {{'i', 'l', 'o', 0}, {'I', 'L', 'O', ' '}}, // Iloko -> Ilokano
	{{'i', 'n', 0, 0}, {'I', 'N', 'D', ' '}}, // Indonesian (retired code)
	{{'i', 'n', 0, 0}, {'M', 'L', 'Y', ' '}}, // Indonesian (retired code) -> Malay
	{{'i', 'n', 'g', 0}, {'A', 'T', 'H', ' '}}, // Degexit'an -> Athapaskan
	{{'i', 'n', 'h', 0}, {'I', 'N', 'G', ' '}}, // Ingush
	{{'i', 'o', 0, 0}, {'I', 'D', 'O', ' '}}, // Ido
	{{'i', 'r', 'i', 0}, {0, 0, 0, 0}}, // Rigwe != Irish
	// {{'i', 'r', 'u', 0}, {'I', 'R', 'U', ' '}}, // Irula
	{{'i', 's', 0, 0}, {'I', 'S', 'L', ' '}}, // Icelandic
	{{'i', 's', 'm', 0}, {0, 0, 0, 0}}, // Masimasi != Inari Sami
	{{'i', 't', 0, 0}, {'I', 'T', 'A', ' '}}, // Italian
	{{'i', 't', 'z', 0}, {'M', 'Y', 'N', ' '}}, // Itzá -> Mayan
	{{'i', 'u', 0, 0}, {'I', 'N', 'U', ' '}}, // Inuktitut [macrolanguage]
	{{'i', 'u', 0, 0}, {'I', 'N', 'U', 'K'}}, // Inuktitut [macrolanguage] -> Nunavik Inuktitut
	{{'i', 'w', 0, 0}, {'I', 'W', 'R', ' '}}, // Hebrew (retired code)
	{{'i', 'x', 'l', 0}, {'M', 'Y', 'N', ' '}}, // Ixil -> Mayan
	{{'j', 'a', 0, 0}, {'J', 'A', 'N', ' '}}, // Japanese
	{{'j', 'a', 'c', 0}, {'M', 'Y', 'N', ' '}}, // Popti' -> Mayan
	{{'j', 'a', 'k', 0}, {'M', 'L', 'Y', ' '}}, // Jakun -> Malay
	{{'j', 'a', 'm', 0}, {'J', 'A', 'M', ' '}}, // Jamaican Creole English -> Jamaican Creole
	{{'j', 'a', 'm', 0}, {'C', 'P', 'P', ' '}}, // Jamaican Creole English -> Creoles
	{{'j', 'a', 'n', 0}, {0, 0, 0, 0}}, // Jandai != Japanese
	{{'j', 'a', 'x', 0}, {'M', 'L', 'Y', ' '}}, // Jambi Malay -> Malay
	{{'j', 'b', 'e', 0}, {'B', 'B', 'R', ' '}}, // Judeo-Berber -> Berber
	{{'j', 'b', 'n', 0}, {'B', 'B', 'R', ' '}}, // Nafusi -> Berber
	// {{'j', 'b', 'o', 0}, {'J', 'B', 'O', ' '}}, // Lojban
	// {{'j', 'c', 't', 0}, {'J', 'C', 'T', ' '}}, // Krymchak
	// {{'j', 'd', 't', 0}, {'J', 'D', 'T', ' '}}, // Judeo-Tat
	{{'j', 'g', 'o', 0}, {'B', 'M', 'L', ' '}}, // Ngomba -> Bamileke
	{{'j', 'i', 0, 0}, {'J', 'I', 'I', ' '}}, // Yiddish (retired code)
	{{'j', 'i', 'i', 0}, {0, 0, 0, 0}}, // Jiiddu != Yiddish
	{{'j', 'k', 'm', 0}, {'K', 'R', 'N', ' '}}, // Mobwa Karen -> Karen
	{{'j', 'k', 'p', 0}, {'K', 'R', 'N', ' '}}, // Paku Karen -> Karen
	{{'j', 'u', 'd', 0}, {0, 0, 0, 0}}, // Worodougou != Ladino
	{{'j', 'u', 'l', 0}, {0, 0, 0, 0}}, // Jirel != Jula
	{{'j', 'v', 0, 0}, {'J', 'A', 'V', ' '}}, // Javanese
	{{'j', 'v', 'd', 0}, {'C', 'P', 'P', ' '}}, // Javindo -> Creoles
	{{'j', 'w', 0, 0}, {'J', 'A', 'V', ' '}}, // Javanese (retired code)
	{{'k', 'a', 0, 0}, {'K', 'A', 'T', ' '}}, // Georgian
	{{'k', 'a', 'a', 0}, {'K', 'R', 'K', ' '}}, // Karakalpak
	{{'k', 'a', 'b', 0}, {'K', 'A', 'B', '0'}}, // Kabyle
	{{'k', 'a', 'b', 0}, {'B', 'B', 'R', ' '}}, // Kabyle -> Berber
	{{'k', 'a', 'c', 0}, {0, 0, 0, 0}}, // Kachin != Kachchi
	{{'k', 'a', 'm', 0}, {'K', 'M', 'B', ' '}}, // Kamba (Kenya)
	{{'k', 'a', 'r', 0}, {'K', 'R', 'N', ' '}}, // Karen [collection]
	// {{'k', 'a', 'w', 0}, {'K', 'A', 'W', ' '}}, // Kawi (Old Javanese)
	// {{'k', 'b', 'c', 0}, {'K', 'B', 'C', ' '}}, // Kadiwéu
	{{'k', 'b', 'd', 0}, {'K', 'A', 'B', ' '}}, // Kabardian
	{{'k', 'b', 'y', 0}, {'K', 'N', 'R', ' '}}, // Manga Kanuri -> Kanuri
	{{'k', 'c', 'a', 0}, {'K', 'H', 'K', ' '}}, // Khanty -> Khanty-Kazim
	{{'k', 'c', 'a', 0}, {'K', 'H', 'S', ' '}}, // Khanty -> Khanty-Shurishkar
	{{'k', 'c', 'a', 0}, {'K', 'H', 'V', ' '}}, // Khanty -> Khanty-Vakhi
	{{'k', 'c', 'n', 0}, {'C', 'P', 'P', ' '}}, // Nubi -> Creoles
	// {{'k', 'd', 'e', 0}, {'K', 'D', 'E', ' '}}, // Makonde
	{{'k', 'd', 'r', 0}, {'K', 'R', 'M', ' '}}, // Karaim
	{{'k', 'd', 't', 0}, {'K', 'U', 'Y', ' '}}, // Kuy
	{{'k', 'e', 'a', 0}, {'K', 'E', 'A', ' '}}, // Kabuverdianu (Crioulo)
	{{'k', 'e', 'a', 0}, {'C', 'P', 'P', ' '}}, // Kabuverdianu -> Creoles
	{{'k', 'e', 'b', 0}, {0, 0, 0, 0}}, // Kélé != Kebena
	{{'k', 'e', 'k', 0}, {'K', 'E', 'K', ' '}}, // Kekchi
	{{'k', 'e', 'k', 0}, {'M', 'Y', 'N', ' '}}, // Kekchí -> Mayan
	{{'k', 'e', 'x', 0}, {'K', 'K', 'N', ' '}}, // Kukna -> Kokni
	{{'k', 'f', 'a', 0}, {'K', 'O', 'D', ' '}}, // Kodava -> Kodagu
	{{'k', 'f', 'r', 0}, {'K', 'A', 'C', ' '}}, // Kachhi -> Kachchi
	{{'k', 'f', 'x', 0}, {'K', 'U', 'L', ' '}}, // Kullu Pahari -> Kulvi
	{{'k', 'f', 'y', 0}, {'K', 'M', 'N', ' '}}, // Kumaoni
	{{'k', 'g', 0, 0}, {'K', 'O', 'N', '0'}}, // Kongo [macrolanguage]
	{{'k', 'g', 'e', 0}, {0, 0, 0, 0}}, // Komering != Khutsuri Georgian
	// {{'k', 'g', 'f', 0}, {'K', 'G', 'F', ' '}}, // Kube
	{{'k', 'h', 'a', 0}, {'K', 'S', 'I', ' '}}, // Khasi
	{{'k', 'h', 'b', 0}, {'X', 'B', 'D', ' '}}, // Lü
	{{'k', 'h', 'k', 0}, {'M', 'N', 'G', ' '}}, // Halh Mongolian -> Mongolian
	{{'k', 'h', 'n', 0}, {0, 0, 0, 0}}, // Khandesi != Khamti Shan (Microsoft fonts)
	{{'k', 'h', 's', 0}, {0, 0, 0, 0}}, // Kasua != Khanty-Shurishkar
	{{'k', 'h', 't', 0}, {'K', 'H', 'T', ' '}}, // Khamti -> Khamti Shan
	{{'k', 'h', 't', 0}, {'K', 'H', 'N', ' '}}, // Khamti -> Khamti Shan (Microsoft fonts)
	{{'k', 'h', 'v', 0}, {0, 0, 0, 0}}, // Khvarshi != Khanty-Vakhi
	// {{'k', 'h', 'w', 0}, {'K', 'H', 'W', ' '}}, // Khowar
	{{'k', 'i', 0, 0}, {'K', 'I', 'K', ' '}}, // Kikuyu (Gikuyu)
	{{'k', 'i', 's', 0}, {0, 0, 0, 0}}, // Kis != Kisii
	{{'k', 'i', 'u', 0}, {'K', 'I', 'U', ' '}}, // Kirmanjki
	{{'k', 'i', 'u', 0}, {'Z', 'Z', 'A', ' '}}, // Kirmanjki -> Zazaki
	{{'k', 'j', 0, 0}, {'K', 'U', 'A', ' '}}, // Kuanyama
	{{'k', 'j', 'b', 0}, {'M', 'Y', 'N', ' '}}, // Q'anjob'al -> Mayan
	// {{'k', 'j', 'd', 0}, {'K', 'J', 'D', ' '}}, // Southern Kiwai
	{{'k', 'j', 'h', 0}, {'K', 'H', 'A', ' '}}, // Khakas -> Khakass
	// {{'k', 'j', 'j', 0}, {'K', 'J', 'J', ' '}}, // Khinalugh -> Khinalug
	{{'k', 'j', 'p', 0}, {'K', 'J', 'P', ' '}}, // Pwo Eastern Karen -> Eastern Pwo Karen
	{{'k', 'j', 'p', 0}, {'K', 'R', 'N', ' '}}, // Pwo Eastern Karen -> Karen
	{{'k', 'j', 't', 0}, {'K', 'R', 'N', ' '}}, // Phrae Pwo Karen -> Karen
	// {{'k', 'j', 'z', 0}, {'K', 'J', 'Z', ' '}}, // Bumthangkha
	{{'k', 'k', 0, 0}, {'K', 'A', 'Z', ' '}}, // Kazakh
	{{'k', 'k', 'n', 0}, {0, 0, 0, 0}}, // Kon Keu != Kokni
	{{'k', 'k', 'z', 0}, {'A', 'T', 'H', ' '}}, // Kaska -> Athapaskan
	{{'k', 'l', 0, 0}, {'G', 'R', 'N', ' '}}, // Greenlandic
	{{'k', 'l', 'm', 0}, {0, 0, 0, 0}}, // Migum != Kalmyk
	{{'k', 'l', 'n', 0}, {'K', 'A', 'L', ' '}}, // Kalenjin [macrolanguage]
	{{'k', 'm', 0, 0}, {'K', 'H', 'M', ' '}}, // Khmer
	{{'k', 'm', 'b', 0}, {'M', 'B', 'N', ' '}}, // Kimbundu -> Mbundu
	// {{'k', 'm', 'g', 0}, {'K', 'M', 'G', ' '}}, // Kâte
	{{'k', 'm', 'n', 0}, {0, 0, 0, 0}}, // Awtuw != Kumaoni
	{{'k', 'm', 'o', 0}, {0, 0, 0, 0}}, // Kwoma != Komo
	{{'k', 'm', 'r', 0}, {'K', 'U', 'R', ' '}}, // Northern Kurdish -> Kurdish
	{{'k', 'm', 's', 0}, {0, 0, 0, 0}}, // Kamasau != Komso
	{{'k', 'm', 'v', 0}, {'C', 'P', 'P', ' '}}, // Karipúna Creole French -> Creoles
	{{'k', 'm', 'w', 0}, {'K', 'M', 'O', ' '}}, // Komo (Democratic Republic of Congo)
	// {{'k', 'm', 'z', 0}, {'K', 'M', 'Z', ' '}}, // Khorasani Turkish -> Khorasani Turkic
	{{'k', 'n', 0, 0}, {'K', 'A', 'N', ' '}}, // Kannada
	{{'k', 'n', 'c', 0}, {'K', 'N', 'R', ' '}}, // Central Kanuri -> Kanuri
	{{'k', 'n', 'g', 0}, {'K', 'O', 'N', '0'}}, // Koongo -> Kongo
	{{'k', 'n', 'j', 0}, {'M', 'Y', 'N', ' '}}, // Western Kanjobal -> Mayan
	{{'k', 'n', 'n', 0}, {'K', 'O', 'K', ' '}}, // Konkani
	{{'k', 'n', 'r', 0}, {0, 0, 0, 0}}, // Kaningra != Kanuri
	{{'k', 'o', 0, 0}, {'K', 'O', 'R', ' '}}, // Korean
	{{'k', 'o', 0, 0}, {'K', 'O', 'H', ' '}}, // Korean -> Korean Old Hangul
	{{'k', 'o', 'd', 0}, {0, 0, 0, 0}}, // Kodi != Kodagu
	{{'k', 'o', 'h', 0}, {0, 0, 0, 0}}, // Koyo != Korean Old Hangul
	{{'k', 'o', 'i', 0}, {'K', 'O', 'P', ' '}}, // Komi-Permyak
	{{'k', 'o', 'i', 0}, {'K', 'O', 'M', ' '}}, // Komi-Permyak -> Komi
	// {{'k', 'o', 'k', 0}, {'K', 'O', 'K', ' '}}, // Konkani [macrolanguage]
	{{'k', 'o', 'p', 0}, {0, 0, 0, 0}}, // Waube != Komi-Permyak
	// {{'k', 'o', 's', 0}, {'K', 'O', 'S', ' '}}, // Kosraean
	{{'k', 'o', 'y', 0}, {'A', 'T', 'H', ' '}}, // Koyukon -> Athapaskan
	{{'k', 'o', 'z', 0}, {0, 0, 0, 0}}, // Korak != Komi-Zyrian
	{{'k', 'p', 'e', 0}, {'K', 'P', 'L', ' '}}, // Kpelle [macrolanguage]
	{{'k', 'p', 'l', 0}, {0, 0, 0, 0}}, // Kpala != Kpelle
	{{'k', 'p', 'p', 0}, {'K', 'R', 'N', ' '}}, // Paku Karen (retired code) -> Karen
	{{'k', 'p', 'v', 0}, {'K', 'O', 'Z', ' '}}, // Komi-Zyrian
	{{'k', 'p', 'v', 0}, {'K', 'O', 'M', ' '}}, // Komi-Zyrian -> Komi
	{{'k', 'p', 'y', 0}, {'K', 'Y', 'K', ' '}}, // Koryak
	{{'k', 'q', 's', 0}, {'K', 'I', 'S', ' '}}, // Northern Kissi -> Kisii
	{{'k', 'q', 'y', 0}, {'K', 'R', 'T', ' '}}, // Koorete
	{{'k', 'r', 0, 0}, {'K', 'N', 'R', ' '}}, // Kanuri [macrolanguage]
	{{'k', 'r', 'c', 0}, {'K', 'A', 'R', ' '}}, // Karachay-Balkar -> Karachay
	{{'k', 'r', 'c', 0}, {'B', 'A', 'L', ' '}}, // Karachay-Balkar -> Balkar
	{{'k', 'r', 'i', 0}, {'K', 'R', 'I', ' '}}, // Krio
	{{'k', 'r', 'i', 0}, {'C', 'P', 'P', ' '}}, // Krio -> Creoles
	{{'k', 'r', 'k', 0}, {0, 0, 0, 0}}, // Kerek != Karakalpak
	// {{'k', 'r', 'l', 0}, {'K', 'R', 'L', ' '}}, // Karelian
	{{'k', 'r', 'm', 0}, {0, 0, 0, 0}}, // Krim (retired code) != Karaim
	{{'k', 'r', 'n', 0}, {0, 0, 0, 0}}, // Sapo != Karen
	{{'k', 'r', 't', 0}, {'K', 'N', 'R', ' '}}, // Tumari Kanuri -> Kanuri
	{{'k', 'r', 'u', 0}, {'K', 'U', 'U', ' '}}, // Kurukh
	{{'k', 's', 0, 0}, {'K', 'S', 'H', ' '}}, // Kashmiri
	{{'k', 's', 'h', 0}, {'K', 'S', 'H', '0'}}, // Kölsch -> Ripuarian
	{{'k', 's', 'i', 0}, {0, 0, 0, 0}}, // Krisa != Khasi
	{{'k', 's', 'm', 0}, {0, 0, 0, 0}}, // Kumba != Kildin Sami
	{{'k', 's', 's', 0}, {'K', 'I', 'S', ' '}}, // Southern Kisi -> Kisii
	// {{'k', 's', 'u', 0}, {'K', 'S', 'U', ' '}}, // Khamyang
	{{'k', 's', 'w', 0}, {'K', 'S', 'W', ' '}}, // S’gaw Karen
	{{'k', 's', 'w', 0}, {'K', 'R', 'N', ' '}}, // S'gaw Karen -> Karen
	{{'k', 't', 'b', 0}, {'K', 'E', 'B', ' '}}, // Kambaata -> Kebena
	{{'k', 't', 'u', 0}, {'K', 'O', 'N', ' '}}, // Kituba (Democratic Republic of Congo) -> Kikongo
	{{'k', 't', 'w', 0}, {'A', 'T', 'H', ' '}}, // Kato -> Athapaskan
	{{'k', 'u', 0, 0}, {'K', 'U', 'R', ' '}}, // Kurdish [macrolanguage]
	{{'k', 'u', 'i', 0}, {0, 0, 0, 0}}, // Kuikúro-Kalapálo != Kui
	{{'k', 'u', 'l', 0}, {0, 0, 0, 0}}, // Kulere != Kulvi
	// {{'k', 'u', 'm', 0}, {'K', 'U', 'M', ' '}}, // Kumyk
	{{'k', 'u', 'u', 0}, {'A', 'T', 'H', ' '}}, // Upper Kuskokwim -> Athapaskan
	{{'k', 'u', 'w', 0}, {'B', 'A', 'D', '0'}}, // Kpagua -> Banda
	{{'k', 'u', 'y', 0}, {0, 0, 0, 0}}, // Kuuku-Ya'u != Kuy
	{{'k', 'v', 0, 0}, {'K', 'O', 'M', ' '}}, // Komi [macrolanguage]
	{{'k', 'v', 'b', 0}, {'M', 'L', 'Y', ' '}}, // Kubu -> Malay
	{{'k', 'v', 'l', 0}, {'K', 'R', 'N', ' '}}, // Kayaw -> Karen
	{{'k', 'v', 'q', 0}, {'K', 'V', 'Q', ' '}}, // Geba Karen
	{{'k', 'v', 'q', 0}, {'K', 'R', 'N', ' '}}, // Geba Karen -> Karen
	{{'k', 'v', 'r', 0}, {'M', 'L', 'Y', ' '}}, // Kerinci -> Malay
	{{'k', 'v', 't', 0}, {'K', 'R', 'N', ' '}}, // Lahta Karen -> Karen
	{{'k', 'v', 'u', 0}, {'K', 'R', 'N', ' '}}, // Yinbaw Karen -> Karen
	{{'k', 'v', 'y', 0}, {'K', 'R', 'N', ' '}}, // Yintale Karen -> Karen
	{{'k', 'w', 0, 0}, {'C', 'O', 'R', ' '}}, // Cornish
	// {{'k', 'w', 'k', 0}, {'K', 'W', 'K', ' '}}, // Kwakʼwala
	{{'k', 'w', 'w', 0}, {'C', 'P', 'P', ' '}}, // Kwinti -> Creoles
	{{'k', 'w', 'y', 0}, {'K', 'O', 'N', '0'}}, // San Salvador Kongo -> Kongo
	{{'k', 'x', 'c', 0}, {'K', 'M', 'S', ' '}}, // Konso -> Komso
	{{'k', 'x', 'd', 0}, {'M', 'L', 'Y', ' '}}, // Brunei -> Malay
	{{'k', 'x', 'f', 0}, {'K', 'R', 'N', ' '}}, // Manumanaw Karen -> Karen
	{{'k', 'x', 'k', 0}, {'K', 'R', 'N', ' '}}, // Zayein Karen -> Karen
	{{'k', 'x', 'l', 0}, {'K', 'U', 'U', ' '}}, // Nepali Kurux (retired code) -> Kurukh
	{{'k', 'x', 'u', 0}, {'K', 'U', 'I', ' '}}, // Kui (India) (retired code)
	{{'k', 'y', 0, 0}, {'K', 'I', 'R', ' '}}, // Kirghiz (Kyrgyz)
	{{'k', 'y', 'k', 0}, {0, 0, 0, 0}}, // Kamayo != Koryak
	{{'k', 'y', 'u', 0}, {'K', 'Y', 'U', ' '}}, // Western Kayah
	{{'k', 'y', 'u', 0}, {'K', 'R', 'N', ' '}}, // Western Kayah -> Karen
	{{'l', 'a', 0, 0}, {'L', 'A', 'T', ' '}}, // Latin
	{{'l', 'a', 'c', 0}, {'M', 'Y', 'N', ' '}}, // Lacandon -> Mayan
	{{'l', 'a', 'd', 0}, {'J', 'U', 'D', ' '}}, // Ladino
	{{'l', 'a', 'h', 0}, {0, 0, 0, 0}}, // Lahnda [macrolanguage] != Lahuli
	{{'l', 'a', 'k', 0}, {0, 0, 0, 0}}, // Laka (Nigeria) (retired code) != Lak
	{{'l', 'a', 'm', 0}, {0, 0, 0, 0}}, // Lamba != Lambani
	{{'l', 'a', 'z', 0}, {0, 0, 0, 0}}, // Aribwatsa != Laz
	{{'l', 'b', 0, 0}, {'L', 'T', 'Z', ' '}}, // Luxembourgish
	{{'l', 'b', 'e', 0}, {'L', 'A', 'K', ' '}}, // Lak
	{{'l', 'b', 'j', 0}, {'L', 'D', 'K', ' '}}, // Ladakhi
	{{'l', 'b', 'l', 0}, {'B', 'I', 'K', ' '}}, // Libon Bikol -> Bikol
	{{'l', 'c', 'e', 0}, {'M', 'L', 'Y', ' '}}, // Loncong -> Malay
	{{'l', 'c', 'f', 0}, {'M', 'L', 'Y', ' '}}, // Lubu -> Malay
	{{'l', 'd', 'i', 0}, {'K', 'O', 'N', '0'}}, // Laari -> Kongo
	{{'l', 'd', 'k', 0}, {0, 0, 0, 0}}, // Leelau != Ladakhi
	// {{'l', 'e', 'f', 0}, {'L', 'E', 'F', ' '}}, // Lelemi
	// {{'l', 'e', 'z', 0}, {'L', 'E', 'Z', ' '}}, // Lezghian -> Lezgi
	{{'l', 'g', 0, 0}, {'L', 'U', 'G', ' '}}, // Ganda
	{{'l', 'i', 0, 0}, {'L', 'I', 'M', ' '}}, // Limburgish
	{{'l', 'i', 'f', 0}, {'L', 'M', 'B', ' '}}, // Limbu
	// {{'l', 'i', 'j', 0}, {'L', 'I', 'J', ' '}}, // Ligurian
	{{'l', 'i', 'r', 0}, {'C', 'P', 'P', ' '}}, // Liberian English -> Creoles
	// {{'l', 'i', 's', 0}, {'L', 'I', 'S', ' '}}, // Lisu
	// {{'l', 'i', 'v', 0}, {'L', 'I', 'V', ' '}}, // Liv
	{{'l', 'i', 'w', 0}, {'M', 'L', 'Y', ' '}}, // Col -> Malay
	{{'l', 'i', 'y', 0}, {'B', 'A', 'D', '0'}}, // Banda-Bambari -> Banda
	// {{'l', 'j', 'p', 0}, {'L', 'J', 'P', ' '}}, // Lampung Api -> Lampung
	{{'l', 'k', 'b', 0}, {'L', 'U', 'H', ' '}}, // Kabras -> Luyia
	// {{'l', 'k', 'i', 0}, {'L', 'K', 'I', ' '}}, // Laki
	{{'l', 'k', 'o', 0}, {'L', 'U', 'H', ' '}}, // Khayo -> Luyia
	{{'l', 'k', 's', 0}, {'L', 'U', 'H', ' '}}, // Kisa -> Luyia
	{{'l', 'l', 'd', 0}, {'L', 'A', 'D', ' '}}, // Ladin
	{{'l', 'm', 'a', 0}, {0, 0, 0, 0}}, // East Limba != Low Mari
	{{'l', 'm', 'b', 0}, {0, 0, 0, 0}}, // Merei != Limbu
	{{'l', 'm', 'n', 0}, {'L', 'A', 'M', ' '}}, // Lambadi -> Lambani
	// {{'l', 'm', 'o', 0}, {'L', 'M', 'O', ' '}}, // Lombard
	{{'l', 'm', 'w', 0}, {0, 0, 0, 0}}, // Lake Miwok != Lomwe
	{{'l', 'n', 0, 0}, {'L', 'I', 'N', ' '}}, // Lingala
	{{'l', 'n', 'a', 0}, {'B', 'A', 'D', '0'}}, // Langbashe -> Banda
	{{'l', 'n', 'l', 0}, {'B', 'A', 'D', '0'}}, // South Central Banda -> Banda
	{{'l', 'o', 0, 0}, {'L', 'A', 'O', ' '}}, // Lao
	// {{'l', 'o', 'm', 0}, {'L', 'O', 'M', ' '}}, // Loma (Liberia)
	{{'l', 'o', 'u', 0}, {'C', 'P', 'P', ' '}}, // Louisiana Creole -> Creoles
	// {{'l', 'p', 'o', 0}, {'L', 'P', 'O', ' '}}, // Lipo
	// {{'l', 'r', 'c', 0}, {'L', 'R', 'C', ' '}}, // Northern Luri -> Luri
	{{'l', 'r', 'i', 0}, {'L', 'U', 'H', ' '}}, // Marachi -> Luyia
	{{'l', 'r', 'm', 0}, {'L', 'U', 'H', ' '}}, // Marama -> Luyia
	{{'l', 'r', 't', 0}, {'C', 'P', 'P', ' '}}, // Larantuka Malay -> Creoles
	{{'l', 's', 'b', 0}, {0, 0, 0, 0}}, // Burundian Sign Language != Lower Sorbian
	{{'l', 's', 'm', 0}, {'L', 'U', 'H', ' '}}, // Saamia -> Luyia
	{{'l', 't', 0, 0}, {'L', 'T', 'H', ' '}}, // Lithuanian
	{{'l', 't', 'g', 0}, {'L', 'V', 'I', ' '}}, // Latgalian -> Latvian
	{{'l', 't', 'h', 0}, {0, 0, 0, 0}}, // Thur != Lithuanian
	{{'l', 't', 'o', 0}, {'L', 'U', 'H', ' '}}, // Tsotso -> Luyia
	{{'l', 't', 's', 0}, {'L', 'U', 'H', ' '}}, // Tachoni -> Luyia
	{{'l', 'u', 0, 0}, {'L', 'U', 'B', ' '}}, // Luba-Katanga
	// {{'l', 'u', 'a', 0}, {'L', 'U', 'A', ' '}}, // Luba-Lulua
	{{'l', 'u', 'h', 0}, {'Z', 'H', 'S', ' '}}, // Leizhou Chinese -> Chinese, Simplified
	// {{'l', 'u', 'o', 0}, {'L', 'U', 'O', ' '}}, // Luo (Kenya and Tanzania)
	{{'l', 'u', 's', 0}, {'M', 'I', 'Z', ' '}}, // Lushai -> Mizo
	{{'l', 'u', 's', 0}, {'Q', 'I', 'N', ' '}}, // Lushai -> Chin
	// {{'l', 'u', 't', 0}, {'L', 'U', 'T', ' '}}, // Lushootseed
	{{'l', 'u', 'y', 0}, {'L', 'U', 'H', ' '}}, // Luyia [macrolanguage]
	{{'l', 'u', 'z', 0}, {'L', 'R', 'C', ' '}}, // Southern Luri -> Luri
	{{'l', 'v', 0, 0}, {'L', 'V', 'I', ' '}}, // Latvian [macrolanguage]
	{{'l', 'v', 'i', 0}, {0, 0, 0, 0}}, // Lavi != Latvian
	{{'l', 'v', 's', 0}, {'L', 'V', 'I', ' '}}, // Standard Latvian -> Latvian
	{{'l', 'w', 'g', 0}, {'L', 'U', 'H', ' '}}, // Wanga -> Luyia
	{{'l', 'z', 'h', 0}, {'Z', 'H', 'T', ' '}}, // Literary Chinese -> Chinese, Traditional
	{{'l', 'z', 'z', 0}, {'L', 'A', 'Z', ' '}}, // Laz
	// {{'m', 'a', 'd', 0}, {'M', 'A', 'D', ' '}}, // Madurese -> Madura
	// {{'m', 'a', 'g', 0}, {'M', 'A', 'G', ' '}}, // Magahi
	{{'m', 'a', 'i', 0}, {'M', 'T', 'H', ' '}}, // Maithili
	{{'m', 'a', 'j', 0}, {0, 0, 0, 0}}, // Jalapa De Díaz Mazatec != Majang
	{{'m', 'a', 'k', 0}, {'M', 'K', 'R', ' '}}, // Makasar
	{{'m', 'a', 'm', 0}, {'M', 'A', 'M', ' '}}, // Mam
	{{'m', 'a', 'm', 0}, {'M', 'Y', 'N', ' '}}, // Mam -> Mayan
	{{'m', 'a', 'n', 0}, {'M', 'N', 'K', ' '}}, // Mandingo [macrolanguage] -> Maninka
	{{'m', 'a', 'p', 0}, {0, 0, 0, 0}}, // Austronesian [collection] != Mapudungun
	{{'m', 'a', 'w', 0}, {0, 0, 0, 0}}, // Mampruli != Marwari
	{{'m', 'a', 'x', 0}, {'M', 'L', 'Y', ' '}}, // North Moluccan Malay -> Malay
	{{'m', 'a', 'x', 0}, {'C', 'P', 'P', ' '}}, // North Moluccan Malay -> Creoles
	{{'m', 'b', 'f', 0}, {'C', 'P', 'P', ' '}}, // Baba Malay -> Creoles
	{{'m', 'b', 'n', 0}, {0, 0, 0, 0}}, // Macaguán != Mbundu
	// {{'m', 'b', 'o', 0}, {'M', 'B', 'O', ' '}}, // Mbo (Cameroon)
	{{'m', 'c', 'h', 0}, {0, 0, 0, 0}}, // Maquiritari != Manchu
	{{'m', 'c', 'm', 0}, {'C', 'P', 'P', ' '}}, // Malaccan Creole Portuguese -> Creoles
	{{'m', 'c', 'r', 0}, {0, 0, 0, 0}}, // Menya != Moose Cree
	{{'m', 'c', 't', 0}, {'B', 'T', 'I', ' '}}, // Mengisa -> Beti
	{{'m', 'd', 'e', 0}, {0, 0, 0, 0}}, // Maba (Chad) != Mende
	{{'m', 'd', 'f', 0}, {'M', 'O', 'K', ' '}}, // Moksha
	// {{'m', 'd', 'r', 0}, {'M', 'D', 'R', ' '}}, // Mandar
	{{'m', 'd', 'y', 0}, {'M', 'L', 'E', ' '}}, // Male
	{{'m', 'e', 'n', 0}, {'M', 'D', 'E', ' '}}, // Mende (Sierra Leone)
	{{'m', 'e', 'o', 0}, {'M', 'L', 'Y', ' '}}, // Kedah Malay -> Malay
	// {{'m', 'e', 'r', 0}, {'M', 'E', 'R', ' '}}, // Meru
	// {{'m', 'e', 'v', 0}, {'M', 'E', 'V', ' '}}, // Mano
	{{'m', 'f', 'a', 0}, {'M', 'F', 'A', ' '}}, // Pattani Malay
	{{'m', 'f', 'a', 0}, {'M', 'L', 'Y', ' '}}, // Pattani Malay -> Malay
	{{'m', 'f', 'b', 0}, {'M', 'L', 'Y', ' '}}, // Bangka -> Malay
	{{'m', 'f', 'e', 0}, {'M', 'F', 'E', ' '}}, // Morisyen
	{{'m', 'f', 'e', 0}, {'C', 'P', 'P', ' '}}, // Morisyen -> Creoles
	{{'m', 'f', 'p', 0}, {'C', 'P', 'P', ' '}}, // Makassar Malay -> Creoles
	{{'m', 'g', 0, 0}, {'M', 'L', 'G', ' '}}, // Malagasy [macrolanguage]
	{{'m', 'g', 'a', 0}, {'S', 'G', 'A', ' '}}, // Middle Irish (900-1200) -> Old Irish
	{{'m', 'h', 0, 0}, {'M', 'A', 'H', ' '}}, // Marshallese
	{{'m', 'h', 'c', 0}, {'M', 'Y', 'N', ' '}}, // Mocho -> Mayan
	{{'m', 'h', 'r', 0}, {'L', 'M', 'A', ' '}}, // Eastern Mari -> Low Mari
	{{'m', 'h', 'v', 0}, {'A', 'R', 'K', ' '}}, // Arakanese (retired code) -> Rakhine
	{{'m', 'i', 0, 0}, {'M', 'R', 'I', ' '}}, // Maori
	{{'m', 'i', 'n', 0}, {'M', 'I', 'N', ' '}}, // Minangkabau
	{{'m', 'i', 'n', 0}, {'M', 'L', 'Y', ' '}}, // Minangkabau -> Malay
	{{'m', 'i', 'z', 0}, {0, 0, 0, 0}}, // Coatzospan Mixtec != Mizo
	{{'m', 'k', 0, 0}, {'M', 'K', 'D', ' '}}, // Macedonian
	{{'m', 'k', 'n', 0}, {'C', 'P', 'P', ' '}}, // Kupang Malay -> Creoles
	{{'m', 'k', 'r', 0}, {0, 0, 0, 0}}, // Malas != Makasar
	{{'m', 'k', 'u', 0}, {'M', 'N', 'K', ' '}}, // Konyanka Maninka -> Maninka
	// {{'m', 'k', 'w', 0}, {'M', 'K', 'W', ' '}}, // Kituba (Congo)
	{{'m', 'l', 0, 0}, {'M', 'A', 'L', ' '}}, // Malayalam -> Malayalam Traditional
	{{'m', 'l', 0, 0}, {'M', 'L', 'R', ' '}}, // Malayalam -> Malayalam Reformed
	{{'m', 'l', 'e', 0}, {0, 0, 0, 0}}, // Manambu != Male
	{{'m', 'l', 'n', 0}, {0, 0, 0, 0}}, // Malango != Malinke
	{{'m', 'l', 'q', 0}, {'M', 'L', 'N', ' '}}, // Western Maninkakan -> Malinke
	{{'m', 'l', 'q', 0}, {'M', 'N', 'K', ' '}}, // Western Maninkakan -> Maninka
	{{'m', 'l', 'r', 0}, {0, 0, 0, 0}}, // Vame != Malayalam Reformed
	{{'m', 'm', 'r', 0}, {'H', 'M', 'N', ' '}}, // Western Xiangxi Miao -> Hmong
	{{'m', 'n', 0, 0}, {'M', 'N', 'G', ' '}}, // Mongolian [macrolanguage]
	{{'m', 'n', 'c', 0}, {'M', 'C', 'H', ' '}}, // Manchu
	{{'m', 'n', 'd', 0}, {0, 0, 0, 0}}, // Mondé != Mandinka
	{{'m', 'n', 'g', 0}, {0, 0, 0, 0}}, // Eastern Mnong != Mongolian
	{{'m', 'n', 'h', 0}, {'B', 'A', 'D', '0'}}, // Mono (Democratic Republic of Congo) -> Banda
	// {{'m', 'n', 'i', 0}, {'M', 'N', 'I', ' '}}, // Manipuri
	{{'m', 'n', 'k', 0}, {'M', 'N', 'D', ' '}}, // Mandinka
	{{'m', 'n', 'k', 0}, {'M', 'N', 'K', ' '}}, // Mandinka -> Maninka
	{{'m', 'n', 'p', 0}, {'Z', 'H', 'S', ' '}}, // Min Bei Chinese -> Chinese, Simplified
	{{'m', 'n', 's', 0}, {'M', 'A', 'N', ' '}}, // Mansi
	{{'m', 'n', 'w', 0}, {'M', 'O', 'N', ' '}}, // Mon
	{{'m', 'n', 'w', 0}, {'M', 'O', 'N', 'T'}}, // Mon -> Thailand Mon
	{{'m', 'n', 'x', 0}, {0, 0, 0, 0}}, // Manikion != Manx
	{{'m', 'o', 0, 0}, {'M', 'O', 'L', ' '}}, // Moldavian (retired code)
	{{'m', 'o', 0, 0}, {'R', 'O', 'M', ' '}}, // Moldavian (retired code) -> Romanian
	{{'m', 'o', 'd', 0}, {'C', 'P', 'P', ' '}}, // Mobilian -> Creoles
	// {{'m', 'o', 'h', 0}, {'M', 'O', 'H', ' '}}, // Mohawk
	{{'m', 'o', 'k', 0}, {0, 0, 0, 0}}, // Morori != Moksha
	{{'m', 'o', 'p', 0}, {'M', 'Y', 'N', ' '}}, // Mopán Maya -> Mayan
	{{'m', 'o', 'r', 0}, {0, 0, 0, 0}}, // Moro != Moroccan
	// {{'m', 'o', 's', 0}, {'M', 'O', 'S', ' '}}, // Mossi
	{{'m', 'p', 'e', 0}, {'M', 'A', 'J', ' '}}, // Majang
	{{'m', 'q', 'g', 0}, {'M', 'L', 'Y', ' '}}, // Kota Bangun Kutai Malay -> Malay
	{{'m', 'r', 0, 0}, {'M', 'A', 'R', ' '}}, // Marathi
	{{'m', 'r', 'h', 0}, {'Q', 'I', 'N', ' '}}, // Mara -> Chin
	{{'m', 'r', 'j', 0}, {'H', 'M', 'A', ' '}}, // Western Mari -> High Mari
	{{'m', 's', 0, 0}, {'M', 'L', 'Y', ' '}}, // Malay [macrolanguage]
	{{'m', 's', 'c', 0}, {'M', 'N', 'K', ' '}}, // Sankaran Maninka -> Maninka
	{{'m', 's', 'h', 0}, {'M', 'L', 'G', ' '}}, // Masikoro Malagasy -> Malagasy
	{{'m', 's', 'i', 0}, {'M', 'L', 'Y', ' '}}, // Sabah Malay -> Malay
	{{'m', 's', 'i', 0}, {'C', 'P', 'P', ' '}}, // Sabah Malay -> Creoles
	{{'m', 't', 0, 0}, {'M', 'T', 'S', ' '}}, // Maltese
	{{'m', 't', 'h', 0}, {0, 0, 0, 0}}, // Munggui != Maithili
	{{'m', 't', 'r', 0}, {'M', 'A', 'W', ' '}}, // Mewari -> Marwari
	{{'m', 't', 's', 0}, {0, 0, 0, 0}}, // Yora != Maltese
	{{'m', 'u', 'd', 0}, {'C', 'P', 'P', ' '}}, // Mednyj Aleut -> Creoles
	{{'m', 'u', 'i', 0}, {'M', 'L', 'Y', ' '}}, // Musi -> Malay
	{{'m', 'u', 'n', 0}, {0, 0, 0, 0}}, // Munda [collection] != Mundari
	{{'m', 'u', 'p', 0}, {'R', 'A', 'J', ' '}}, // Malvi -> Rajasthani
	{{'m', 'u', 'q', 0}, {'H', 'M', 'N', ' '}}, // Eastern Xiangxi Miao -> Hmong
	// {{'m', 'u', 's', 0}, {'M', 'U', 'S', ' '}}, // Creek -> Muscogee
	{{'m', 'v', 'b', 0}, {'A', 'T', 'H', ' '}}, // Mattole -> Athapaskan
	{{'m', 'v', 'e', 0}, {'M', 'A', 'W', ' '}}, // Marwari (Pakistan)
	{{'m', 'v', 'f', 0}, {'M', 'N', 'G', ' '}}, // Peripheral Mongolian -> Mongolian
	{{'m', 'w', 'k', 0}, {'M', 'N', 'K', ' '}}, // Kita Maninkakan -> Maninka
	// {{'m', 'w', 'l', 0}, {'M', 'W', 'L', ' '}}, // Mirandese
	{{'m', 'w', 'q', 0}, {'Q', 'I', 'N', ' '}}, // Mün Chin -> Chin
	{{'m', 'w', 'r', 0}, {'M', 'A', 'W', ' '}}, // Marwari [macrolanguage]
	{{'m', 'w', 'w', 0}, {'M', 'W', 'W', ' '}}, // Hmong Daw
	{{'m', 'w', 'w', 0}, {'H', 'M', 'N', ' '}}, // Hmong Daw -> Hmong
	{{'m', 'y', 0, 0}, {'B', 'R', 'M', ' '}}, // Burmese
	{{'m', 'y', 'm', 0}, {'M', 'E', 'N', ' '}}, // Me’en
	// {{'m', 'y', 'n', 0}, {'M', 'Y', 'N', ' '}}, // Mayan [collection]
	{{'m', 'y', 'q', 0}, {'M', 'N', 'K', ' '}}, // Forest Maninka (retired code) -> Maninka
	{{'m', 'y', 'v', 0}, {'E', 'R', 'Z', ' '}}, // Erzya
	{{'m', 'z', 'b', 0}, {'B', 'B', 'R', ' '}}, // Tumzabt -> Berber
	// {{'m', 'z', 'n', 0}, {'M', 'Z', 'N', ' '}}, // Mazanderani
	{{'m', 'z', 's', 0}, {'C', 'P', 'P', ' '}}, // Macanese -> Creoles
	{{'n', 'a', 0, 0}, {'N', 'A', 'U', ' '}}, // Nauru -> Nauruan
	{{'n', 'a', 'g', 0}, {'N', 'A', 'G', ' '}}, // Naga Pidgin -> Naga-Assamese
	{{'n', 'a', 'g', 0}, {'C', 'P', 'P', ' '}}, // Naga Pidgin -> Creoles
	// {{'n', 'a', 'h', 0}, {'N', 'A', 'H', ' '}}, // Nahuatl [collection]
	{{'n', 'a', 'n', 0}, {'Z', 'H', 'S', ' '}}, // Min Nan Chinese -> Chinese, Simplified
	// {{'n', 'a', 'p', 0}, {'N', 'A', 'P', ' '}}, // Neapolitan
	{{'n', 'a', 's', 0}, {0, 0, 0, 0}}, // Naasioi != Naskapi
	{{'n', 'a', 'z', 0}, {'N', 'A', 'H', ' '}}, // Coatepec Nahuatl -> Nahuatl
	{{'n', 'b', 0, 0}, {'N', 'O', 'R', ' '}}, // Norwegian Bokmål -> Norwegian
	{{'n', 'c', 'h', 0}, {'N', 'A', 'H', ' '}}, // Central Huasteca Nahuatl -> Nahuatl
	{{'n', 'c', 'i', 0}, {'N', 'A', 'H', ' '}}, // Classical Nahuatl -> Nahuatl
	{{'n', 'c', 'j', 0}, {'N', 'A', 'H', ' '}}, // Northern Puebla Nahuatl -> Nahuatl
	{{'n', 'c', 'l', 0}, {'N', 'A', 'H', ' '}}, // Michoacán Nahuatl -> Nahuatl
	{{'n', 'c', 'r', 0}, {0, 0, 0, 0}}, // Ncane != N-Cree
	{{'n', 'c', 'x', 0}, {'N', 'A', 'H', ' '}}, // Central Puebla Nahuatl -> Nahuatl
	{{'n', 'd', 0, 0}, {'N', 'D', 'B', ' '}}, // North Ndebele -> Ndebele
	{{'n', 'd', 'b', 0}, {0, 0, 0, 0}}, // Kenswei Nsei != Ndebele
	// {{'n', 'd', 'c', 0}, {'N', 'D', 'C', ' '}}, // Ndau
	{{'n', 'd', 'g', 0}, {0, 0, 0, 0}}, // Ndengereko != Ndonga
	// {{'n', 'd', 's', 0}, {'N', 'D', 'S', ' '}}, // Low Saxon
	{{'n', 'e', 0, 0}, {'N', 'E', 'P', ' '}}, // Nepali [macrolanguage]
	{{'n', 'e', 'f', 0}, {'C', 'P', 'P', ' '}}, // Nefamese -> Creoles
	// {{'n', 'e', 'w', 0}, {'N', 'E', 'W', ' '}}, // Newari
	{{'n', 'g', 0, 0}, {'N', 'D', 'G', ' '}}, // Ndonga
	// {{'n', 'g', 'a', 0}, {'N', 'G', 'A', ' '}}, // Ngbaka
	{{'n', 'g', 'l', 0}, {'L', 'M', 'W', ' '}}, // Lomwe
	{{'n', 'g', 'm', 0}, {'C', 'P', 'P', ' '}}, // Ngatik Men's Creole -> Creoles
	{{'n', 'g', 'o', 0}, {'S', 'X', 'T', ' '}}, // Ngoni (retired code) -> Sutu
	{{'n', 'g', 'r', 0}, {0, 0, 0, 0}}, // Engdewu != Nagari
	{{'n', 'g', 'u', 0}, {'N', 'A', 'H', ' '}}, // Guerrero Nahuatl -> Nahuatl
	{{'n', 'h', 'c', 0}, {'N', 'A', 'H', ' '}}, // Tabasco Nahuatl -> Nahuatl
	{{'n', 'h', 'd', 0}, {'G', 'U', 'A', ' '}}, // Chiripá -> Guarani
	{{'n', 'h', 'e', 0}, {'N', 'A', 'H', ' '}}, // Eastern Huasteca Nahuatl -> Nahuatl
	{{'n', 'h', 'g', 0}, {'N', 'A', 'H', ' '}}, // Tetelcingo Nahuatl -> Nahuatl
	{{'n', 'h', 'i', 0}, {'N', 'A', 'H', ' '}}, // Zacatlán-Ahuacatlán-Tepetzintla Nahuatl -> Nahuatl
	{{'n', 'h', 'k', 0}, {'N', 'A', 'H', ' '}}, // Isthmus-Cosoleacaque Nahuatl -> Nahuatl
	{{'n', 'h', 'm', 0}, {'N', 'A', 'H', ' '}}, // Morelos Nahuatl -> Nahuatl
	{{'n', 'h', 'n', 0}, {'N', 'A', 'H', ' '}}, // Central Nahuatl -> Nahuatl
	{{'n', 'h', 'p', 0}, {'N', 'A', 'H', ' '}}, // Isthmus-Pajapan Nahuatl -> Nahuatl
	{{'n', 'h', 'q', 0}, {'N', 'A', 'H', ' '}}, // Huaxcaleca Nahuatl -> Nahuatl
	{{'n', 'h', 't', 0}, {'N', 'A', 'H', ' '}}, // Ometepec Nahuatl -> Nahuatl
	{{'n', 'h', 'v', 0}, {'N', 'A', 'H', ' '}}, // Temascaltepec Nahuatl -> Nahuatl
	{{'n', 'h', 'w', 0}, {'N', 'A', 'H', ' '}}, // Western Huasteca Nahuatl -> Nahuatl
	{{'n', 'h', 'x', 0}, {'N', 'A', 'H', ' '}}, // Isthmus-Mecayapan Nahuatl -> Nahuatl
	{{'n', 'h', 'y', 0}, {'N', 'A', 'H', ' '}}, // Northern Oaxaca Nahuatl -> Nahuatl
	{{'n', 'h', 'z', 0}, {'N', 'A', 'H', ' '}}, // Santa María La Alta Nahuatl -> Nahuatl
	{{'n', 'i', 'q', 0}, {'K', 'A', 'L', ' '}}, // Nandi -> Kalenjin
	{{'n', 'i', 's', 0}, {0, 0, 0, 0}}, // Nimi != Nisi
	// {{'n', 'i', 'u', 0}, {'N', 'I', 'U', ' '}}, // Niuean
	{{'n', 'i', 'v', 0}, {'G', 'I', 'L', ' '}}, // Gilyak
	{{'n', 'j', 't', 0}, {'C', 'P', 'P', ' '}}, // Ndyuka-Trio Pidgin -> Creoles
	{{'n', 'j', 'z', 0}, {'N', 'I', 'S', ' '}}, // Nyishi -> Nisi
	{{'n', 'k', 'o', 0}, {0, 0, 0, 0}}, // Nkonya != N’Ko
	{{'n', 'k', 'x', 0}, {'I', 'J', 'O', ' '}}, // Nkoroo -> Ijo
	{{'n', 'l', 0, 0}, {'N', 'L', 'D', ' '}}, // Dutch
	{{'n', 'l', 'a', 0}, {'B', 'M', 'L', ' '}}, // Ngombale -> Bamileke
	{{'n', 'l', 'e', 0}, {'L', 'U', 'H', ' '}}, // East Nyala -> Luyia
	{{'n', 'l', 'n', 0}, {'N', 'A', 'H', ' '}}, // Durango Nahuatl (retired code) -> Nahuatl
	{{'n', 'l', 'v', 0}, {'N', 'A', 'H', ' '}}, // Orizaba Nahuatl -> Nahuatl
	{{'n', 'n', 0, 0}, {'N', 'Y', 'N', ' '}}, // Norwegian Nynorsk (Nynorsk, Norwegian)
	{{'n', 'n', 'h', 0}, {'B', 'M', 'L', ' '}}, // Ngiemboon -> Bamileke
	{{'n', 'n', 'z', 0}, {'B', 'M', 'L', ' '}}, // Nda'nda' -> Bamileke
	{{'n', 'o', 0, 0}, {'N', 'O', 'R', ' '}}, // Norwegian [macrolanguage]
	{{'n', 'o', 'd', 0}, {'N', 'T', 'A', ' '}}, // Northern Thai -> Northern Tai
	// {{'n', 'o', 'e', 0}, {'N', 'O', 'E', ' '}}, // Nimadi
	// {{'n', 'o', 'g', 0}, {'N', 'O', 'G', ' '}}, // Nogai
	// {{'n', 'o', 'p', 0}, {'N', 'O', 'P', ' '}}, // Numanggang
	// {{'n', 'o', 'v', 0}, {'N', 'O', 'V', ' '}}, // Novial
	{{'n', 'p', 'i', 0}, {'N', 'E', 'P', ' '}}, // Nepali
	{{'n', 'p', 'l', 0}, {'N', 'A', 'H', ' '}}, // Southeastern Puebla Nahuatl -> Nahuatl
	{{'n', 'q', 'o', 0}, {'N', 'K', 'O', ' '}}, // N’Ko
	{{'n', 'r', 0, 0}, {'N', 'D', 'B', ' '}}, // South Ndebele -> Ndebele
	{{'n', 's', 'k', 0}, {'N', 'A', 'S', ' '}}, // Naskapi
	{{'n', 's', 'm', 0}, {0, 0, 0, 0}}, // Sumi Naga != Northern Sami
	// {{'n', 's', 'o', 0}, {'N', 'S', 'O', ' '}}, // Northern Sotho
	{{'n', 's', 'u', 0}, {'N', 'A', 'H', ' '}}, // Sierra Negra Nahuatl -> Nahuatl
	{{'n', 't', 'o', 0}, {0, 0, 0, 0}}, // Ntomba != Esperanto
	{{'n', 'u', 'e', 0}, {'B', 'A', 'D', '0'}}, // Ngundu -> Banda
	// {{'n', 'u', 'k', 0}, {'N', 'U', 'K', ' '}}, // Nuu-chah-nulth
	{{'n', 'u', 'u', 0}, {'B', 'A', 'D', '0'}}, // Ngbundu -> Banda
	{{'n', 'u', 'z', 0}, {'N', 'A', 'H', ' '}}, // Tlamacazapa Nahuatl -> Nahuatl
	{{'n', 'v', 0, 0}, {'N', 'A', 'V', ' '}}, // Navajo
	{{'n', 'v', 0, 0}, {'A', 'T', 'H', ' '}}, // Navajo -> Athapaskan
	{{'n', 'w', 'e', 0}, {'B', 'M', 'L', ' '}}, // Ngwe -> Bamileke
	{{'n', 'y', 0, 0}, {'C', 'H', 'I', ' '}}, // Chichewa (Chewa, Nyanja)
	{{'n', 'y', 'd', 0}, {'L', 'U', 'H', ' '}}, // Nyore -> Luyia
	// {{'n', 'y', 'm', 0}, {'N', 'Y', 'M', ' '}}, // Nyamwezi
	{{'n', 'y', 'n', 0}, {'N', 'K', 'L', ' '}}, // Nyankole
	// {{'n', 'z', 'a', 0}, {'N', 'Z', 'A', ' '}}, // Tigon Mbembe -> Mbembe Tigon
	{{'o', 'c', 0, 0}, {'O', 'C', 'I', ' '}}, // Occitan (post 1500)
	{{'o', 'j', 0, 0}, {'O', 'J', 'B', ' '}}, // Ojibwa [macrolanguage] -> Ojibway
	// {{'o', 'j', 'b', 0}, {'O', 'J', 'B', ' '}}, // Northwestern Ojibwa -> Ojibway
	{{'o', 'j', 'c', 0}, {'O', 'J', 'B', ' '}}, // Central Ojibwa -> Ojibway
	{{'o', 'j', 'g', 0}, {'O', 'J', 'B', ' '}}, // Eastern Ojibwa -> Ojibway
	{{'o', 'j', 's', 0}, {'O', 'C', 'R', ' '}}, // Severn Ojibwa -> Oji-Cree
	{{'o', 'j', 's', 0}, {'O', 'J', 'B', ' '}}, // Severn Ojibwa -> Ojibway
	{{'o', 'j', 'w', 0}, {'O', 'J', 'B', ' '}}, // Western Ojibwa -> Ojibway
	{{'o', 'k', 'd', 0}, {'I', 'J', 'O', ' '}}, // Okodia -> Ijo
	{{'o', 'k', 'i', 0}, {'K', 'A', 'L', ' '}}, // Okiek -> Kalenjin
	{{'o', 'k', 'm', 0}, {'K', 'O', 'H', ' '}}, // Middle Korean (10th-16th cent.) -> Korean Old Hangul
	{{'o', 'k', 'r', 0}, {'I', 'J', 'O', ' '}}, // Kirike -> Ijo
	{{'o', 'm', 0, 0}, {'O', 'R', 'O', ' '}}, // Oromo [macrolanguage]
	// {{'o', 'n', 'e', 0}, {'O', 'N', 'E', ' '}}, // Oneida
	// {{'o', 'n', 'o', 0}, {'O', 'N', 'O', ' '}}, // Onondaga
	{{'o', 'n', 'x', 0}, {'C', 'P', 'P', ' '}}, // Onin Based Pidgin -> Creoles
	{{'o', 'o', 'r', 0}, {'C', 'P', 'P', ' '}}, // Oorlams -> Creoles
	{{'o', 'r', 0, 0}, {'O', 'R', 'I', ' '}}, // Odia [macrolanguage]
	{{'o', 'r', 'c', 0}, {'O', 'R', 'O', ' '}}, // Orma -> Oromo
	{{'o', 'r', 'n', 0}, {'M', 'L', 'Y', ' '}}, // Orang Kanaq -> Malay
	{{'o', 'r', 'o', 0}, {0, 0, 0, 0}}, // Orokolo != Oromo
	{{'o', 'r', 'r', 0}, {'I', 'J', 'O', ' '}}, // Oruma -> Ijo
	{{'o', 'r', 's', 0}, {'M', 'L', 'Y', ' '}}, // Orang Seletar -> Malay
	{{'o', 'r', 'y', 0}, {'O', 'R', 'I', ' '}}, // Odia
	{{'o', 's', 0, 0}, {'O', 'S', 'S', ' '}}, // Ossetian
	{{'o', 't', 'w', 0}, {'O', 'J', 'B', ' '}}, // Ottawa -> Ojibway
	{{'o', 'u', 'a', 0}, {'B', 'B', 'R', ' '}}, // Tagargrent -> Berber
	{{'p', 'a', 0, 0}, {'P', 'A', 'N', ' '}}, // Punjabi
	{{'p', 'a', 'a', 0}, {0, 0, 0, 0}}, // Papuan [collection] != Palestinian Aramaic
	// {{'p', 'a', 'g', 0}, {'P', 'A', 'G', ' '}}, // Pangasinan
	{{'p', 'a', 'l', 0}, {0, 0, 0, 0}}, // Pahlavi != Pali
	// {{'p', 'a', 'm', 0}, {'P', 'A', 'M', ' '}}, // Pampanga -> Pampangan
	{{'p', 'a', 'p', 0}, {'P', 'A', 'P', '0'}}, // Papiamento -> Papiamentu
	{{'p', 'a', 'p', 0}, {'C', 'P', 'P', ' '}}, // Papiamento -> Creoles
	{{'p', 'a', 's', 0}, {0, 0, 0, 0}}, // Papasena != Pashto
	// {{'p', 'a', 'u', 0}, {'P', 'A', 'U', ' '}}, // Palauan
	{{'p', 'b', 't', 0}, {'P', 'A', 'S', ' '}}, // Southern Pashto -> Pashto
	{{'p', 'b', 'u', 0}, {'P', 'A', 'S', ' '}}, // Northern Pashto -> Pashto
	// {{'p', 'c', 'c', 0}, {'P', 'C', 'C', ' '}}, // Bouyei
	// {{'p', 'c', 'd', 0}, {'P', 'C', 'D', ' '}}, // Picard
	{{'p', 'c', 'e', 0}, {'P', 'L', 'G', ' '}}, // Ruching Palaung -> Palaung
	{{'p', 'c', 'k', 0}, {'Q', 'I', 'N', ' '}}, // Paite Chin -> Chin
	{{'p', 'c', 'm', 0}, {'C', 'P', 'P', ' '}}, // Nigerian Pidgin -> Creoles
	// {{'p', 'd', 'c', 0}, {'P', 'D', 'C', ' '}}, // Pennsylvania German
	{{'p', 'd', 'u', 0}, {'K', 'R', 'N', ' '}}, // Kayan -> Karen
	{{'p', 'e', 'a', 0}, {'C', 'P', 'P', ' '}}, // Peranakan Indonesian -> Creoles
	{{'p', 'e', 'l', 0}, {'M', 'L', 'Y', ' '}}, // Pekal -> Malay
	{{'p', 'e', 's', 0}, {'F', 'A', 'R', ' '}}, // Iranian Persian -> Persian
	{{'p', 'e', 'y', 0}, {'C', 'P', 'P', ' '}}, // Petjo -> Creoles
	{{'p', 'g', 'a', 0}, {'A', 'R', 'A', ' '}}, // Sudanese Creole Arabic -> Arabic
	{{'p', 'g', 'a', 0}, {'C', 'P', 'P', ' '}}, // Sudanese Creole Arabic -> Creoles
	// {{'p', 'h', 'k', 0}, {'P', 'H', 'K', ' '}}, // Phake
	{{'p', 'i', 0, 0}, {'P', 'A', 'L', ' '}}, // Pali
	{{'p', 'i', 'h', 0}, {'P', 'I', 'H', ' '}}, // Pitcairn-Norfolk -> Norfolk
	{{'p', 'i', 'h', 0}, {'C', 'P', 'P', ' '}}, // Pitcairn-Norfolk -> Creoles
	{{'p', 'i', 'l', 0}, {0, 0, 0, 0}}, // Yom != Filipino
	{{'p', 'i', 's', 0}, {'C', 'P', 'P', ' '}}, // Pijin -> Creoles
	{{'p', 'k', 'h', 0}, {'Q', 'I', 'N', ' '}}, // Pankhu -> Chin
	{{'p', 'k', 'o', 0}, {'K', 'A', 'L', ' '}}, // Pökoot -> Kalenjin
	{{'p', 'l', 0, 0}, {'P', 'L', 'K', ' '}}, // Polish
	{{'p', 'l', 'g', 0}, {'P', 'L', 'G', '0'}}, // Pilagá
	{{'p', 'l', 'k', 0}, {0, 0, 0, 0}}, // Kohistani Shina != Polish
	{{'p', 'l', 'l', 0}, {'P', 'L', 'G', ' '}}, // Shwe Palaung -> Palaung
	{{'p', 'l', 'n', 0}, {'C', 'P', 'P', ' '}}, // Palenquero -> Creoles
	{{'p', 'l', 'p', 0}, {'P', 'A', 'P', ' '}}, // Palpa (retired code)
	{{'p', 'l', 't', 0}, {'M', 'L', 'G', ' '}}, // Plateau Malagasy -> Malagasy
	{{'p', 'm', 'l', 0}, {'C', 'P', 'P', ' '}}, // Lingua Franca -> Creoles
	// {{'p', 'm', 's', 0}, {'P', 'M', 'S', ' '}}, // Piemontese
	{{'p', 'm', 'y', 0}, {'C', 'P', 'P', ' '}}, // Papuan Malay -> Creoles
	// {{'p', 'n', 'b', 0}, {'P', 'N', 'B', ' '}}, // Western Panjabi
	{{'p', 'o', 'c', 0}, {'M', 'Y', 'N', ' '}}, // Poqomam -> Mayan
	{{'p', 'o', 'h', 0}, {'P', 'O', 'H', ' '}}, // Poqomchi' -> Pocomchi
	{{'p', 'o', 'h', 0}, {'M', 'Y', 'N', ' '}}, // Poqomchi' -> Mayan
	// {{'p', 'o', 'n', 0}, {'P', 'O', 'N', ' '}}, // Pohnpeian
	{{'p', 'o', 'v', 0}, {'C', 'P', 'P', ' '}}, // Upper Guinea Crioulo -> Creoles
	{{'p', 'p', 'a', 0}, {'B', 'A', 'G', ' '}}, // Pao (retired code) -> Baghelkhandi
	{{'p', 'r', 'e', 0}, {'C', 'P', 'P', ' '}}, // Principense -> Creoles
	// {{'p', 'r', 'o', 0}, {'P', 'R', 'O', ' '}}, // Old Provençal (to 1500) -> Provençal / Old Provençal
	{{'p', 'r', 'p', 0}, {'G', 'U', 'J', ' '}}, // Parsi (retired code) -> Gujarati
	{{'p', 'r', 's', 0}, {'D', 'R', 'I', ' '}}, // Dari
	{{'p', 'r', 's', 0}, {'F', 'A', 'R', ' '}}, // Dari -> Persian
	{{'p', 's', 0, 0}, {'P', 'A', 'S', ' '}}, // Pashto [macrolanguage]
	{{'p', 's', 'e', 0}, {'M', 'L', 'Y', ' '}}, // Central Malay -> Malay
	{{'p', 's', 't', 0}, {'P', 'A', 'S', ' '}}, // Central Pashto -> Pashto
	{{'p', 't', 0, 0}, {'P', 'T', 'G', ' '}}, // Portuguese
	{{'p', 'u', 'b', 0}, {'Q', 'I', 'N', ' '}}, // Purum -> Chin
	{{'p', 'u', 'z', 0}, {'Q', 'I', 'N', ' '}}, // Purum Naga (retired code) -> Chin
	{{'p', 'w', 'o', 0}, {'P', 'W', 'O', ' '}}, // Pwo Western Karen -> Western Pwo Karen
	{{'p', 'w', 'o', 0}, {'K', 'R', 'N', ' '}}, // Pwo Western Karen -> Karen
	{{'p', 'w', 'w', 0}, {'K', 'R', 'N', ' '}}, // Pwo Northern Karen -> Karen
	{{'q', 'u', 0, 0}, {'Q', 'U', 'Z', ' '}}, // Quechua [macrolanguage]
	{{'q', 'u', 'b', 0}, {'Q', 'W', 'H', ' '}}, // Huallaga Huánuco Quechua -> Quechua (Peru)
	{{'q', 'u', 'b', 0}, {'Q', 'U', 'Z', ' '}}, // Huallaga Huánuco Quechua -> Quechua
	{{'q', 'u', 'c', 0}, {'Q', 'U', 'C', ' '}}, // K’iche’
	{{'q', 'u', 'c', 0}, {'M', 'Y', 'N', ' '}}, // K'iche' -> Mayan
	{{'q', 'u', 'd', 0}, {'Q', 'V', 'I', ' '}}, // Calderón Highland Quichua -> Quechua (Ecuador)
	{{'q', 'u', 'd', 0}, {'Q', 'U', 'Z', ' '}}, // Calderón Highland Quichua -> Quechua
	{{'q', 'u', 'f', 0}, {'Q', 'U', 'Z', ' '}}, // Lambayeque Quechua -> Quechua
	{{'q', 'u', 'g', 0}, {'Q', 'V', 'I', ' '}}, // Chimborazo Highland Quichua -> Quechua (Ecuador)
	{{'q', 'u', 'g', 0}, {'Q', 'U', 'Z', ' '}}, // Chimborazo Highland Quichua -> Quechua
	{{'q', 'u', 'h', 0}, {'Q', 'U', 'H', ' '}}, // South Bolivian Quechua -> Quechua (Bolivia)
	{{'q', 'u', 'h', 0}, {'Q', 'U', 'Z', ' '}}, // South Bolivian Quechua -> Quechua
	{{'q', 'u', 'k', 0}, {'Q', 'U', 'Z', ' '}}, // Chachapoyas Quechua -> Quechua
	{{'q', 'u', 'l', 0}, {'Q', 'U', 'H', ' '}}, // North Bolivian Quechua -> Quechua (Bolivia)
	{{'q', 'u', 'l', 0}, {'Q', 'U', 'Z', ' '}}, // North Bolivian Quechua -> Quechua
	{{'q', 'u', 'm', 0}, {'M', 'Y', 'N', ' '}}, // Sipacapense -> Mayan
	{{'q', 'u', 'p', 0}, {'Q', 'V', 'I', ' '}}, // Southern Pastaza Quechua -> Quechua (Ecuador)
	{{'q', 'u', 'p', 0}, {'Q', 'U', 'Z', ' '}}, // Southern Pastaza Quechua -> Quechua
	{{'q', 'u', 'r', 0}, {'Q', 'W', 'H', ' '}}, // Yanahuanca Pasco Quechua -> Quechua (Peru)
	{{'q', 'u', 'r', 0}, {'Q', 'U', 'Z', ' '}}, // Yanahuanca Pasco Quechua -> Quechua
	{{'q', 'u', 's', 0}, {'Q', 'U', 'H', ' '}}, // Santiago del Estero Quichua -> Quechua (Bolivia)
	{{'q', 'u', 's', 0}, {'Q', 'U', 'Z', ' '}}, // Santiago del Estero Quichua -> Quechua
	{{'q', 'u', 'v', 0}, {'M', 'Y', 'N', ' '}}, // Sacapulteco -> Mayan
	{{'q', 'u', 'w', 0}, {'Q', 'V', 'I', ' '}}, // Tena Lowland Quichua -> Quechua (Ecuador)
	{{'q', 'u', 'w', 0}, {'Q', 'U', 'Z', ' '}}, // Tena Lowland Quichua -> Quechua
	{{'q', 'u', 'x', 0}, {'Q', 'W', 'H', ' '}}, // Yauyos Quechua -> Quechua (Peru)
	{{'q', 'u', 'x', 0}, {'Q', 'U', 'Z', ' '}}, // Yauyos Quechua -> Quechua
	{{'q', 'u', 'y', 0}, {'Q', 'U', 'Z', ' '}}, // Ayacucho Quechua -> Quechua
	// {{'q', 'u', 'z', 0}, {'Q', 'U', 'Z', ' '}}, // Cusco Quechua -> Quechua
	{{'q', 'v', 'a', 0}, {'Q', 'W', 'H', ' '}}, // Ambo-Pasco Quechua -> Quechua (Peru)
	{{'q', 'v', 'a', 0}, {'Q', 'U', 'Z', ' '}}, // Ambo-Pasco Quechua -> Quechua
	{{'q', 'v', 'c', 0}, {'Q', 'U', 'Z', ' '}}, // Cajamarca Quechua -> Quechua
	{{'q', 'v', 'e', 0}, {'Q', 'U', 'Z', ' '}}, // Eastern Apurímac Quechua -> Quechua
	{{'q', 'v', 'h', 0}, {'Q', 'W', 'H', ' '}}, // Huamalíes-Dos de Mayo Huánuco Quechua -> Quechua (Peru)
	{{'q', 'v', 'h', 0}, {'Q', 'U', 'Z', ' '}}, // Huamalíes-Dos de Mayo Huánuco Quechua -> Quechua
	{{'q', 'v', 'i', 0}, {'Q', 'V', 'I', ' '}}, // Imbabura Highland Quichua -> Quechua (Ecuador)
	{{'q', 'v', 'i', 0}, {'Q', 'U', 'Z', ' '}}, // Imbabura Highland Quichua -> Quechua
	{{'q', 'v', 'j', 0}, {'Q', 'V', 'I', ' '}}, // Loja Highland Quichua -> Quechua (Ecuador)
	{{'q', 'v', 'j', 0}, {'Q', 'U', 'Z', ' '}}, // Loja Highland Quichua -> Quechua
	{{'q', 'v', 'l', 0}, {'Q', 'W', 'H', ' '}}, // Cajatambo North Lima Quechua -> Quechua (Peru)
	{{'q', 'v', 'l', 0}, {'Q', 'U', 'Z', ' '}}, // Cajatambo North Lima Quechua -> Quechua
	{{'q', 'v', 'm', 0}, {'Q', 'W', 'H', ' '}}, // Margos-Yarowilca-Lauricocha Quechua -> Quechua (Peru)
	{{'q', 'v', 'm', 0}, {'Q', 'U', 'Z', ' '}}, // Margos-Yarowilca-Lauricocha Quechua -> Quechua
	{{'q', 'v', 'n', 0}, {'Q', 'W', 'H', ' '}}, // North Junín Quechua -> Quechua (Peru)
	{{'q', 'v', 'n', 0}, {'Q', 'U', 'Z', ' '}}, // North Junín Quechua -> Quechua
	{{'q', 'v', 'o', 0}, {'Q', 'V', 'I', ' '}}, // Napo Lowland Quechua -> Quechua (Ecuador)
	{{'q', 'v', 'o', 0}, {'Q', 'U', 'Z', ' '}}, // Napo Lowland Quechua -> Quechua
	{{'q', 'v', 'p', 0}, {'Q', 'W', 'H', ' '}}, // Pacaraos Quechua -> Quechua (Peru)
	{{'q', 'v', 'p', 0}, {'Q', 'U', 'Z', ' '}}, // Pacaraos Quechua -> Quechua
	{{'q', 'v', 's', 0}, {'Q', 'U', 'Z', ' '}}, // San Martín Quechua -> Quechua
	{{'q', 'v', 'w', 0}, {'Q', 'W', 'H', ' '}}, // Huaylla Wanca Quechua -> Quechua (Peru)
	{{'q', 'v', 'w', 0}, {'Q', 'U', 'Z', ' '}}, // Huaylla Wanca Quechua -> Quechua
	{{'q', 'v', 'z', 0}, {'Q', 'V', 'I', ' '}}, // Northern Pastaza Quichua -> Quechua (Ecuador)
	{{'q', 'v', 'z', 0}, {'Q', 'U', 'Z', ' '}}, // Northern Pastaza Quichua -> Quechua
	{{'q', 'w', 'a', 0}, {'Q', 'W', 'H', ' '}}, // Corongo Ancash Quechua -> Quechua (Peru)
	{{'q', 'w', 'a', 0}, {'Q', 'U', 'Z', ' '}}, // Corongo Ancash Quechua -> Quechua
	{{'q', 'w', 'c', 0}, {'Q', 'U', 'Z', ' '}}, // Classical Quechua -> Quechua
	{{'q', 'w', 'h', 0}, {'Q', 'W', 'H', ' '}}, // Huaylas Ancash Quechua -> Quechua (Peru)
	{{'q', 'w', 'h', 0}, {'Q', 'U', 'Z', ' '}}, // Huaylas Ancash Quechua -> Quechua
	{{'q', 'w', 's', 0}, {'Q', 'W', 'H', ' '}}, // Sihuas Ancash Quechua -> Quechua (Peru)
	{{'q', 'w', 's', 0}, {'Q', 'U', 'Z', ' '}}, // Sihuas Ancash Quechua -> Quechua
	{{'q', 'w', 't', 0}, {'A', 'T', 'H', ' '}}, // Kwalhioqua-Tlatskanai -> Athapaskan
	{{'q', 'x', 'a', 0}, {'Q', 'W', 'H', ' '}}, // Chiquián Ancash Quechua -> Quechua (Peru)
	{{'q', 'x', 'a', 0}, {'Q', 'U', 'Z', ' '}}, // Chiquián Ancash Quechua -> Quechua
	{{'q', 'x', 'c', 0}, {'Q', 'W', 'H', ' '}}, // Chincha Quechua -> Quechua (Peru)
	{{'q', 'x', 'c', 0}, {'Q', 'U', 'Z', ' '}}, // Chincha Quechua -> Quechua
	{{'q', 'x', 'h', 0}, {'Q', 'W', 'H', ' '}}, // Panao Huánuco Quechua -> Quechua (Peru)
	{{'q', 'x', 'h', 0}, {'Q', 'U', 'Z', ' '}}, // Panao Huánuco Quechua -> Quechua
	{{'q', 'x', 'l', 0}, {'Q', 'V', 'I', ' '}}, // Salasaca Highland Quichua -> Quechua (Ecuador)
	{{'q', 'x', 'l', 0}, {'Q', 'U', 'Z', ' '}}, // Salasaca Highland Quichua -> Quechua
	{{'q', 'x', 'n', 0}, {'Q', 'W', 'H', ' '}}, // Northern Conchucos Ancash Quechua -> Quechua (Peru)
	{{'q', 'x', 'n', 0}, {'Q', 'U', 'Z', ' '}}, // Northern Conchucos Ancash Quechua -> Quechua
	{{'q', 'x', 'o', 0}, {'Q', 'W', 'H', ' '}}, // Southern Conchucos Ancash Quechua -> Quechua (Peru)
	{{'q', 'x', 'o', 0}, {'Q', 'U', 'Z', ' '}}, // Southern Conchucos Ancash Quechua -> Quechua
	{{'q', 'x', 'p', 0}, {'Q', 'U', 'Z', ' '}}, // Puno Quechua -> Quechua
	{{'q', 'x', 'r', 0}, {'Q', 'V', 'I', ' '}}, // Cañar Highland Quichua -> Quechua (Ecuador)
	{{'q', 'x', 'r', 0}, {'Q', 'U', 'Z', ' '}}, // Cañar Highland Quichua -> Quechua
	{{'q', 'x', 't', 0}, {'Q', 'W', 'H', ' '}}, // Santa Ana de Tusi Pasco Quechua -> Quechua (Peru)
	{{'q', 'x', 't', 0}, {'Q', 'U', 'Z', ' '}}, // Santa Ana de Tusi Pasco Quechua -> Quechua
	{{'q', 'x', 'u', 0}, {'Q', 'U', 'Z', ' '}}, // Arequipa-La Unión Quechua -> Quechua
	{{'q', 'x', 'w', 0}, {'Q', 'W', 'H', ' '}}, // Jauja Wanca Quechua -> Quechua (Peru)
	{{'q', 'x', 'w', 0}, {'Q', 'U', 'Z', ' '}}, // Jauja Wanca Quechua -> Quechua
	{{'r', 'a', 'g', 0}, {'L', 'U', 'H', ' '}}, // Logooli -> Luyia
	// {{'r', 'a', 'j', 0}, {'R', 'A', 'J', ' '}}, // Rajasthani [macrolanguage]
	{{'r', 'a', 'l', 0}, {'Q', 'I', 'N', ' '}}, // Ralte -> Chin
	// {{'r', 'a', 'r', 0}, {'R', 'A', 'R', ' '}}, // Rarotongan
	{{'r', 'b', 'b', 0}, {'P', 'L', 'G', ' '}}, // Rumai Palaung -> Palaung
	{{'r', 'b', 'l', 0}, {'B', 'I', 'K', ' '}}, // Miraya Bikol -> Bikol
	{{'r', 'c', 'f', 0}, {'C', 'P', 'P', ' '}}, // Réunion Creole French -> Creoles
	// {{'r', 'e', 'j', 0}, {'R', 'E', 'J', ' '}}, // Rejang
	// {{'r', 'h', 'g', 0}, {'R', 'H', 'G', ' '}}, // Rohingya
	// {{'r', 'i', 'a', 0}, {'R', 'I', 'A', ' '}}, // Riang (India)
	{{'r', 'i', 'f', 0}, {'R', 'I', 'F', ' '}}, // Tarifit
	{{'r', 'i', 'f', 0}, {'B', 'B', 'R', ' '}}, // Tarifit -> Berber
	// {{'r', 'i', 't', 0}, {'R', 'I', 'T', ' '}}, // Ritharrngu -> Ritarungo
	{{'r', 'k', 'i', 0}, {'A', 'R', 'K', ' '}}, // Rakhine
	// {{'r', 'k', 'w', 0}, {'R', 'K', 'W', ' '}}, // Arakwal
	{{'r', 'm', 0, 0}, {'R', 'M', 'S', ' '}}, // Romansh
	{{'r', 'm', 'c', 0}, {'R', 'O', 'Y', ' '}}, // Carpathian Romani -> Romany
	{{'r', 'm', 'f', 0}, {'R', 'O', 'Y', ' '}}, // Kalo Finnish Romani -> Romany
	{{'r', 'm', 'l', 0}, {'R', 'O', 'Y', ' '}}, // Baltic Romani -> Romany
	{{'r', 'm', 'n', 0}, {'R', 'O', 'Y', ' '}}, // Balkan Romani -> Romany
	{{'r', 'm', 'o', 0}, {'R', 'O', 'Y', ' '}}, // Sinte Romani -> Romany
	{{'r', 'm', 's', 0}, {0, 0, 0, 0}}, // Romanian Sign Language != Romansh
	{{'r', 'm', 'w', 0}, {'R', 'O', 'Y', ' '}}, // Welsh Romani -> Romany
	{{'r', 'm', 'y', 0}, {'R', 'M', 'Y', ' '}}, // Vlax Romani
	{{'r', 'm', 'y', 0}, {'R', 'O', 'Y', ' '}}, // Vlax Romani -> Romany
	{{'r', 'm', 'z', 0}, {'A', 'R', 'K', ' '}}, // Marma -> Rakhine
	{{'r', 'n', 0, 0}, {'R', 'U', 'N', ' '}}, // Rundi
	{{'r', 'o', 0, 0}, {'R', 'O', 'M', ' '}}, // Romanian
	{{'r', 'o', 'm', 0}, {'R', 'O', 'Y', ' '}}, // Romany [macrolanguage]
	{{'r', 'o', 'p', 0}, {'C', 'P', 'P', ' '}}, // Kriol -> Creoles
	{{'r', 't', 'c', 0}, {'Q', 'I', 'N', ' '}}, // Rungtu Chin -> Chin
	// {{'r', 't', 'm', 0}, {'R', 'T', 'M', ' '}}, // Rotuman
	{{'r', 'u', 0, 0}, {'R', 'U', 'S', ' '}}, // Russian
	{{'r', 'u', 'e', 0}, {'R', 'S', 'Y', ' '}}, // Rusyn
	// {{'r', 'u', 'p', 0}, {'R', 'U', 'P', ' '}}, // Aromanian
	{{'r', 'w', 0, 0}, {'R', 'U', 'A', ' '}}, // Kinyarwanda
	{{'r', 'w', 'r', 0}, {'M', 'A', 'W', ' '}}, // Marwari (India)
	{{'s', 'a', 0, 0}, {'S', 'A', 'N', ' '}}, // Sanskrit [macrolanguage]
	{{'s', 'a', 'd', 0}, {0, 0, 0, 0}}, // Sandawe != Sadri
	{{'s', 'a', 'h', 0}, {'Y', 'A', 'K', ' '}}, // Yakut -> Sakha
	{{'s', 'a', 'm', 0}, {'P', 'A', 'A', ' '}}, // Samaritan Aramaic -> Palestinian Aramaic
	// {{'s', 'a', 's', 0}, {'S', 'A', 'S', ' '}}, // Sasak
	// {{'s', 'a', 't', 0}, {'S', 'A', 'T', ' '}}, // Santali
	{{'s', 'a', 'y', 0}, {0, 0, 0, 0}}, // Saya != Sayisi
	{{'s', 'c', 0, 0}, {'S', 'R', 'D', ' '}}, // Sardinian [macrolanguage]
	{{'s', 'c', 'f', 0}, {'C', 'P', 'P', ' '}}, // San Miguel Creole French -> Creoles
	{{'s', 'c', 'h', 0}, {'Q', 'I', 'N', ' '}}, // Sakachep -> Chin
	{{'s', 'c', 'i', 0}, {'C', 'P', 'P', ' '}}, // Sri Lankan Creole Malay -> Creoles
	{{'s', 'c', 'k', 0}, {'S', 'A', 'D', ' '}}, // Sadri
	// {{'s', 'c', 'n', 0}, {'S', 'C', 'N', ' '}}, // Sicilian
	// {{'s', 'c', 'o', 0}, {'S', 'C', 'O', ' '}}, // Scots
	{{'s', 'c', 's', 0}, {'S', 'C', 'S', ' '}}, // North Slavey
	{{'s', 'c', 's', 0}, {'S', 'L', 'A', ' '}}, // North Slavey -> Slavey
	{{'s', 'c', 's', 0}, {'A', 'T', 'H', ' '}}, // North Slavey -> Athapaskan
	{{'s', 'd', 0, 0}, {'S', 'N', 'D', ' '}}, // Sindhi
	{{'s', 'd', 'c', 0}, {'S', 'R', 'D', ' '}}, // Sassarese Sardinian -> Sardinian
	{{'s', 'd', 'h', 0}, {'K', 'U', 'R', ' '}}, // Southern Kurdish -> Kurdish
	{{'s', 'd', 'n', 0}, {'S', 'R', 'D', ' '}}, // Gallurese Sardinian -> Sardinian
	{{'s', 'd', 's', 0}, {'B', 'B', 'R', ' '}}, // Sened -> Berber
	{{'s', 'e', 0, 0}, {'N', 'S', 'M', ' '}}, // Northern Sami
	// {{'s', 'e', 'e', 0}, {'S', 'E', 'E', ' '}}, // Seneca
	{{'s', 'e', 'h', 0}, {'S', 'N', 'A', ' '}}, // Sena
	{{'s', 'e', 'k', 0}, {'A', 'T', 'H', ' '}}, // Sekani -> Athapaskan
	// {{'s', 'e', 'l', 0}, {'S', 'E', 'L', ' '}}, // Selkup
	{{'s', 'e', 'z', 0}, {'Q', 'I', 'N', ' '}}, // Senthang Chin -> Chin
	{{'s', 'f', 'm', 0}, {'S', 'F', 'M', ' '}}, // Small Flowery Miao
	{{'s', 'f', 'm', 0}, {'H', 'M', 'N', ' '}}, // Small Flowery Miao -> Hmong
	{{'s', 'g', 0, 0}, {'S', 'G', 'O', ' '}}, // Sango
	// {{'s', 'g', 'a', 0}, {'S', 'G', 'A', ' '}}, // Old Irish (to 900)
	{{'s', 'g', 'c', 0}, {'K', 'A', 'L', ' '}}, // Kipsigis -> Kalenjin
	{{'s', 'g', 'o', 0}, {0, 0, 0, 0}}, // Songa (retired code) != Sango
	// {{'s', 'g', 's', 0}, {'S', 'G', 'S', ' '}}, // Samogitian
	{{'s', 'g', 'w', 0}, {'C', 'H', 'G', ' '}}, // Sebat Bet Gurage -> Chaha Gurage
	{{'s', 'h', 0, 0}, {'B', 'O', 'S', ' '}}, // Serbo-Croatian [macrolanguage] -> Bosnian
	{{'s', 'h', 0, 0}, {'H', 'R', 'V', ' '}}, // Serbo-Croatian [macrolanguage] -> Croatian
	{{'s', 'h', 0, 0}, {'S', 'R', 'B', ' '}}, // Serbo-Croatian [macrolanguage] -> Serbian
	{{'s', 'h', 'i', 0}, {'S', 'H', 'I', ' '}}, // Tachelhit
	{{'s', 'h', 'i', 0}, {'B', 'B', 'R', ' '}}, // Tachelhit -> Berber
	{{'s', 'h', 'l', 0}, {'Q', 'I', 'N', ' '}}, // Shendu (retired code) -> Chin
	// {{'s', 'h', 'n', 0}, {'S', 'H', 'N', ' '}}, // Shan
	{{'s', 'h', 'u', 0}, {'A', 'R', 'A', ' '}}, // Chadian Arabic -> Arabic
	{{'s', 'h', 'y', 0}, {'B', 'B', 'R', ' '}}, // Tachawit -> Berber
	{{'s', 'i', 0, 0}, {'S', 'N', 'H', ' '}}, // Sinhala (Sinhalese)
	{{'s', 'i', 'b', 0}, {0, 0, 0, 0}}, // Sebop != Sibe
	// {{'s', 'i', 'd', 0}, {'S', 'I', 'D', ' '}}, // Sidamo
	{{'s', 'i', 'g', 0}, {0, 0, 0, 0}}, // Paasaal != Silte Gurage
	{{'s', 'i', 'z', 0}, {'B', 'B', 'R', ' '}}, // Siwi -> Berber
	// {{'s', 'j', 'a', 0}, {'S', 'J', 'A', ' '}}, // Epena
	{{'s', 'j', 'c', 0}, {'Z', 'H', 'S', ' '}}, // Shaojiang Chinese -> Chinese, Simplified
	{{'s', 'j', 'd', 0}, {'K', 'S', 'M', ' '}}, // Kildin Sami
	// {{'s', 'j', 'e', 0}, {'S', 'J', 'E', ' '}}, // Pite Sami
	{{'s', 'j', 'o', 0}, {'S', 'I', 'B', ' '}}, // Xibe -> Sibe
	{{'s', 'j', 's', 0}, {'B', 'B', 'R', ' '}}, // Senhaja De Srair -> Berber
	// {{'s', 'j', 'u', 0}, {'S', 'J', 'U', ' '}}, // Ume Sami
	{{'s', 'k', 0, 0}, {'S', 'K', 'Y', ' '}}, // Slovak
	{{'s', 'k', 'g', 0}, {'M', 'L', 'G', ' '}}, // Sakalava Malagasy -> Malagasy
	{{'s', 'k', 'r', 0}, {'S', 'R', 'K', ' '}}, // Saraiki
	{{'s', 'k', 's', 0}, {0, 0, 0, 0}}, // Maia != Skolt Sami
	{{'s', 'k', 'w', 0}, {'C', 'P', 'P', ' '}}, // Skepi Creole Dutch -> Creoles
	{{'s', 'k', 'y', 0}, {0, 0, 0, 0}}, // Sikaiana != Slovak
	{{'s', 'l', 0, 0}, {'S', 'L', 'V', ' '}}, // Slovenian
	{{'s', 'l', 'a', 0}, {0, 0, 0, 0}}, // Slavic [collection] != Slavey
	{{'s', 'm', 0, 0}, {'S', 'M', 'O', ' '}}, // Samoan
	{{'s', 'm', 'a', 0}, {'S', 'S', 'M', ' '}}, // Southern Sami
	{{'s', 'm', 'd', 0}, {'M', 'B', 'N', ' '}}, // Sama (retired code) -> Mbundu
	{{'s', 'm', 'j', 0}, {'L', 'S', 'M', ' '}}, // Lule Sami
	{{'s', 'm', 'l', 0}, {0, 0, 0, 0}}, // Central Sama != Somali
	{{'s', 'm', 'n', 0}, {'I', 'S', 'M', ' '}}, // Inari Sami
	{{'s', 'm', 's', 0}, {'S', 'K', 'S', ' '}}, // Skolt Sami
	{{'s', 'm', 't', 0}, {'Q', 'I', 'N', ' '}}, // Simte -> Chin
	{{'s', 'n', 0, 0}, {'S', 'N', 'A', '0'}}, // Shona
	{{'s', 'n', 'b', 0}, {'I', 'B', 'A', ' '}}, // Sebuyau (retired code) -> Iban
	{{'s', 'n', 'h', 0}, {0, 0, 0, 0}}, // Shinabo (retired code) != Sinhala (Sinhalese)
	// {{'s', 'n', 'k', 0}, {'S', 'N', 'K', ' '}}, // Soninke
	{{'s', 'o', 0, 0}, {'S', 'M', 'L', ' '}}, // Somali
	{{'s', 'o', 'g', 0}, {0, 0, 0, 0}}, // Sogdian != Sodo Gurage
	// {{'s', 'o', 'p', 0}, {'S', 'O', 'P', ' '}}, // Songe
	{{'s', 'p', 'v', 0}, {'O', 'R', 'I', ' '}}, // Sambalpuri -> Odia
	{{'s', 'p', 'y', 0}, {'K', 'A', 'L', ' '}}, // Sabaot -> Kalenjin
	{{'s', 'q', 0, 0}, {'S', 'Q', 'I', ' '}}, // Albanian [macrolanguage]
	{{'s', 'r', 0, 0}, {'S', 'R', 'B', ' '}}, // Serbian
	{{'s', 'r', 'b', 0}, {0, 0, 0, 0}}, // Sora != Serbian
	{{'s', 'r', 'c', 0}, {'S', 'R', 'D', ' '}}, // Logudorese Sardinian -> Sardinian
	{{'s', 'r', 'k', 0}, {0, 0, 0, 0}}, // Serudung Murut != Saraiki
	{{'s', 'r', 'm', 0}, {'C', 'P', 'P', ' '}}, // Saramaccan -> Creoles
	{{'s', 'r', 'n', 0}, {'C', 'P', 'P', ' '}}, // Sranan Tongo -> Creoles
	{{'s', 'r', 'o', 0}, {'S', 'R', 'D', ' '}}, // Campidanese Sardinian -> Sardinian
	// {{'s', 'r', 'r', 0}, {'S', 'R', 'R', ' '}}, // Serer
	{{'s', 'r', 's', 0}, {'A', 'T', 'H', ' '}}, // Tsuut'ina -> Athapaskan
	{{'s', 's', 0, 0}, {'S', 'W', 'Z', ' '}}, // Swati
	{{'s', 's', 'h', 0}, {'A', 'R', 'A', ' '}}, // Shihhi Arabic -> Arabic
	{{'s', 's', 'l', 0}, {0, 0, 0, 0}}, // Western Sisaala != South Slavey
	{{'s', 's', 'm', 0}, {0, 0, 0, 0}}, // Semnam != Southern Sami
	{{'s', 't', 0, 0}, {'S', 'O', 'T', ' '}}, // Southern Sotho
	{{'s', 't', 'a', 0}, {'C', 'P', 'P', ' '}}, // Settla -> Creoles
	// {{'s', 't', 'q', 0}, {'S', 'T', 'Q', ' '}}, // Saterfriesisch -> Saterland Frisian
	// {{'s', 't', 'r', 0}, {'S', 'T', 'R', ' '}}, // Straits Salish
	{{'s', 't', 'v', 0}, {'S', 'I', 'G', ' '}}, // Silt'e -> Silte Gurage
	{{'s', 'u', 0, 0}, {'S', 'U', 'N', ' '}}, // Sundanese
	// {{'s', 'u', 'k', 0}, {'S', 'U', 'K', ' '}}, // Sukuma
	{{'s', 'u', 'q', 0}, {'S', 'U', 'R', ' '}}, // Suri
	{{'s', 'u', 'r', 0}, {0, 0, 0, 0}}, // Mwaghavul != Suri
	{{'s', 'v', 0, 0}, {'S', 'V', 'E', ' '}}, // Swedish
	// {{'s', 'v', 'a', 0}, {'S', 'V', 'A', ' '}}, // Svan
	{{'s', 'v', 'c', 0}, {'C', 'P', 'P', ' '}}, // Vincentian Creole English -> Creoles
	{{'s', 'v', 'e', 0}, {0, 0, 0, 0}}, // Serili != Swedish
	{{'s', 'w', 0, 0}, {'S', 'W', 'K', ' '}}, // Swahili [macrolanguage]
	{{'s', 'w', 'b', 0}, {'C', 'M', 'R', ' '}}, // Maore Comorian -> Comorian
	{{'s', 'w', 'c', 0}, {'S', 'W', 'K', ' '}}, // Congo Swahili -> Swahili
	{{'s', 'w', 'h', 0}, {'S', 'W', 'K', ' '}}, // Swahili
	{{'s', 'w', 'k', 0}, {0, 0, 0, 0}}, // Malawi Sena != Swahili
	{{'s', 'w', 'n', 0}, {'B', 'B', 'R', ' '}}, // Sawknah -> Berber
	{{'s', 'w', 'v', 0}, {'M', 'A', 'W', ' '}}, // Shekhawati -> Marwari
	// {{'s', 'x', 'u', 0}, {'S', 'X', 'U', ' '}}, // Upper Saxon
	{{'s', 'y', 'c', 0}, {'S', 'Y', 'R', ' '}}, // Classical Syriac -> Syriac
	// {{'s', 'y', 'l', 0}, {'S', 'Y', 'L', ' '}}, // Sylheti
	// {{'s', 'y', 'r', 0}, {'S', 'Y', 'R', ' '}}, // Syriac [macrolanguage]
	// {{'s', 'z', 'l', 0}, {'S', 'Z', 'L', ' '}}, // Silesian
	{{'t', 'a', 0, 0}, {'T', 'A', 'M', ' '}}, // Tamil
	{{'t', 'a', 'a', 0}, {'A', 'T', 'H', ' '}}, // Lower Tanana -> Athapaskan
	// {{'t', 'a', 'b', 0}, {'T', 'A', 'B', ' '}}, // Tabassaran -> Tabasaran
	{{'t', 'a', 'j', 0}, {0, 0, 0, 0}}, // Eastern Tamang != Tajiki
	{{'t', 'a', 'q', 0}, {'T', 'A', 'Q', ' '}}, // Tamasheq
	{{'t', 'a', 'q', 0}, {'T', 'M', 'H', ' '}}, // Tamasheq -> Tamashek
	{{'t', 'a', 'q', 0}, {'B', 'B', 'R', ' '}}, // Tamasheq -> Berber
	{{'t', 'a', 's', 0}, {'C', 'P', 'P', ' '}}, // Tay Boi -> Creoles
	{{'t', 'a', 'u', 0}, {'A', 'T', 'H', ' '}}, // Upper Tanana -> Athapaskan
	// {{'t', 'b', 'v', 0}, {'T', 'B', 'V', ' '}}, // Tobo
	{{'t', 'c', 'b', 0}, {'A', 'T', 'H', ' '}}, // Tanacross -> Athapaskan
	{{'t', 'c', 'e', 0}, {'A', 'T', 'H', ' '}}, // Southern Tutchone -> Athapaskan
	{{'t', 'c', 'h', 0}, {'C', 'P', 'P', ' '}}, // Turks And Caicos Creole English -> Creoles
	{{'t', 'c', 'p', 0}, {'Q', 'I', 'N', ' '}}, // Tawr Chin -> Chin
	{{'t', 'c', 's', 0}, {'C', 'P', 'P', ' '}}, // Torres Strait Creole -> Creoles
	{{'t', 'c', 'y', 0}, {'T', 'U', 'L', ' '}}, // Tulu
	{{'t', 'c', 'z', 0}, {'Q', 'I', 'N', ' '}}, // Thado Chin -> Chin
	// {{'t', 'd', 'c', 0}, {'T', 'D', 'C', ' '}}, // Emberá-Tadó
	// {{'t', 'd', 'd', 0}, {'T', 'D', 'D', ' '}}, // Tai Nüa -> Dehong Dai
	{{'t', 'd', 'x', 0}, {'M', 'L', 'G', ' '}}, // Tandroy-Mahafaly Malagasy -> Malagasy
	{{'t', 'e', 0, 0}, {'T', 'E', 'L', ' '}}, // Telugu
	{{'t', 'e', 'c', 0}, {'K', 'A', 'L', ' '}}, // Terik -> Kalenjin
	{{'t', 'e', 'm', 0}, {'T', 'M', 'N', ' '}}, // Timne -> Temne
	// {{'t', 'e', 't', 0}, {'T', 'E', 'T', ' '}}, // Tetum
	{{'t', 'e', 'z', 0}, {'B', 'B', 'R', ' '}}, // Tetserret -> Berber
	{{'t', 'f', 'n', 0}, {'A', 'T', 'H', ' '}}, // Tanaina -> Athapaskan
	{{'t', 'g', 0, 0}, {'T', 'A', 'J', ' '}}, // Tajik -> Tajiki
	{{'t', 'g', 'h', 0}, {'C', 'P', 'P', ' '}}, // Tobagonian Creole English -> Creoles
	{{'t', 'g', 'j', 0}, {'N', 'I', 'S', ' '}}, // Tagin -> Nisi
	{{'t', 'g', 'n', 0}, {0, 0, 0, 0}}, // Tandaganon != Tongan
	{{'t', 'g', 'r', 0}, {0, 0, 0, 0}}, // Tareng != Tigre
	{{'t', 'g', 'x', 0}, {'A', 'T', 'H', ' '}}, // Tagish -> Athapaskan
	{{'t', 'g', 'y', 0}, {0, 0, 0, 0}}, // Togoyo != Tigrinya
	{{'t', 'h', 0, 0}, {'T', 'H', 'A', ' '}}, // Thai
	// {{'t', 'h', 'p', 0}, {'T', 'H', 'P', ' '}}, // Thompson
	{{'t', 'h', 't', 0}, {'A', 'T', 'H', ' '}}, // Tahltan -> Athapaskan
	{{'t', 'h', 'v', 0}, {'T', 'H', 'V', ' '}}, // Tahaggart Tamahaq
	{{'t', 'h', 'v', 0}, {'T', 'M', 'H', ' '}}, // Tahaggart Tamahaq -> Tamashek
	{{'t', 'h', 'v', 0}, {'B', 'B', 'R', ' '}}, // Tahaggart Tamahaq -> Berber
	{{'t', 'h', 'z', 0}, {'T', 'H', 'Z', ' '}}, // Tayart Tamajeq
	{{'t', 'h', 'z', 0}, {'T', 'M', 'H', ' '}}, // Tayart Tamajeq -> Tamashek
	{{'t', 'h', 'z', 0}, {'B', 'B', 'R', ' '}}, // Tayart Tamajeq -> Berber
	{{'t', 'i', 0, 0}, {'T', 'G', 'Y', ' '}}, // Tigrinya
	{{'t', 'i', 'a', 0}, {'B', 'B', 'R', ' '}}, // Tidikelt Tamazight -> Berber
	{{'t', 'i', 'g', 0}, {'T', 'G', 'R', ' '}}, // Tigre
	// {{'t', 'i', 'v', 0}, {'T', 'I', 'V', ' '}}, // Tiv
	// {{'t', 'j', 'l', 0}, {'T', 'J', 'L', ' '}}, // Tai Laing
	{{'t', 'j', 'o', 0}, {'B', 'B', 'R', ' '}}, // Temacine Tamazight -> Berber
	{{'t', 'k', 0, 0}, {'T', 'K', 'M', ' '}}, // Turkmen
	{{'t', 'k', 'g', 0}, {'M', 'L', 'G', ' '}}, // Tesaka Malagasy -> Malagasy
	{{'t', 'k', 'm', 0}, {0, 0, 0, 0}}, // Takelma != Turkmen
	{{'t', 'l', 0, 0}, {'T', 'G', 'L', ' '}}, // Tagalog
	// {{'t', 'l', 'i', 0}, {'T', 'L', 'I', ' '}}, // Tlingit
	// {{'t', 'l', 'y', 0}, {'T', 'L', 'Y', ' '}}, // Talysh
	{{'t', 'm', 'g', 0}, {'C', 'P', 'P', ' '}}, // Ternateño -> Creoles
	{{'t', 'm', 'h', 0}, {'T', 'M', 'H', ' '}}, // Tamashek [macrolanguage]
	{{'t', 'm', 'h', 0}, {'B', 'B', 'R', ' '}}, // Tamashek [macrolanguage] -> Berber
	{{'t', 'm', 'n', 0}, {0, 0, 0, 0}}, // Taman (Indonesia) != Temne
	{{'t', 'm', 'w', 0}, {'M', 'L', 'Y', ' '}}, // Temuan -> Malay
	{{'t', 'n', 0, 0}, {'T', 'N', 'A', ' '}}, // Tswana
	{{'t', 'n', 'a', 0}, {0, 0, 0, 0}}, // Tacana != Tswana
	{{'t', 'n', 'e', 0}, {0, 0, 0, 0}}, // Tinoc Kallahan (retired code) != Tundra Enets
	{{'t', 'n', 'f', 0}, {'D', 'R', 'I', ' '}}, // Tangshewi (retired code) -> Dari
	{{'t', 'n', 'f', 0}, {'F', 'A', 'R', ' '}}, // Tangshewi (retired code) -> Persian
	{{'t', 'n', 'g', 0}, {0, 0, 0, 0}}, // Tobanga != Tonga
	{{'t', 'o', 0, 0}, {'T', 'G', 'N', ' '}}, // Tonga (Tonga Islands) -> Tongan
	{{'t', 'o', 'd', 0}, {'T', 'O', 'D', '0'}}, // Toma
	{{'t', 'o', 'i', 0}, {'T', 'N', 'G', ' '}}, // Tonga (Zambia)
	{{'t', 'o', 'j', 0}, {'M', 'Y', 'N', ' '}}, // Tojolabal -> Mayan
	{{'t', 'o', 'l', 0}, {'A', 'T', 'H', ' '}}, // Tolowa -> Athapaskan
	{{'t', 'o', 'r', 0}, {'B', 'A', 'D', '0'}}, // Togbo-Vara Banda -> Banda
	{{'t', 'p', 'i', 0}, {'T', 'P', 'I', ' '}}, // Tok Pisin
	{{'t', 'p', 'i', 0}, {'C', 'P', 'P', ' '}}, // Tok Pisin -> Creoles
	{{'t', 'r', 0, 0}, {'T', 'R', 'K', ' '}}, // Turkish
	{{'t', 'r', 'f', 0}, {'C', 'P', 'P', ' '}}, // Trinidadian Creole English -> Creoles
	{{'t', 'r', 'k', 0}, {0, 0, 0, 0}}, // Turkic [collection] != Turkish
	{{'t', 'r', 'u', 0}, {'T', 'U', 'A', ' '}}, // Turoyo -> Turoyo Aramaic
	{{'t', 'r', 'u', 0}, {'S', 'Y', 'R', ' '}}, // Turoyo -> Syriac
	{{'t', 's', 0, 0}, {'T', 'S', 'G', ' '}}, // Tsonga
	{{'t', 's', 'g', 0}, {0, 0, 0, 0}}, // Tausug != Tsonga
	// {{'t', 's', 'j', 0}, {'T', 'S', 'J', ' '}}, // Tshangla
	{{'t', 't', 0, 0}, {'T', 'A', 'T', ' '}}, // Tatar
	{{'t', 't', 'c', 0}, {'M', 'Y', 'N', ' '}}, // Tektiteko -> Mayan
	{{'t', 't', 'm', 0}, {'A', 'T', 'H', ' '}}, // Northern Tutchone -> Athapaskan
	{{'t', 't', 'q', 0}, {'T', 'T', 'Q', ' '}}, // Tawallammat Tamajaq
	{{'t', 't', 'q', 0}, {'T', 'M', 'H', ' '}}, // Tawallammat Tamajaq -> Tamashek
	{{'t', 't', 'q', 0}, {'B', 'B', 'R', ' '}}, // Tawallammat Tamajaq -> Berber
	{{'t', 'u', 'a', 0}, {0, 0, 0, 0}}, // Wiarumus != Turoyo Aramaic
	{{'t', 'u', 'l', 0}, {0, 0, 0, 0}}, // Tula != Tulu
	// {{'t', 'u', 'm', 0}, {'T', 'U', 'M', ' '}}, // Tumbuka
	// {{'t', 'u', 's', 0}, {'T', 'U', 'S', ' '}}, // Tuscarora
	{{'t', 'u', 'u', 0}, {'A', 'T', 'H', ' '}}, // Tututni -> Athapaskan
	{{'t', 'u', 'v', 0}, {0, 0, 0, 0}}, // Turkana != Tuvin
	{{'t', 'u', 'y', 0}, {'K', 'A', 'L', ' '}}, // Tugen -> Kalenjin
	// {{'t', 'v', 'l', 0}, {'T', 'V', 'L', ' '}}, // Tuvalu
	{{'t', 'v', 'y', 0}, {'C', 'P', 'P', ' '}}, // Timor Pidgin -> Creoles
	{{'t', 'w', 0, 0}, {'T', 'W', 'I', ' '}}, // Twi
	{{'t', 'w', 0, 0}, {'A', 'K', 'A', ' '}}, // Twi -> Akan
	{{'t', 'x', 'c', 0}, {'A', 'T', 'H', ' '}}, // Tsetsaut -> Athapaskan
	{{'t', 'x', 'y', 0}, {'M', 'L', 'G', ' '}}, // Tanosy Malagasy -> Malagasy
	{{'t', 'y', 0, 0}, {'T', 'H', 'T', ' '}}, // Tahitian
	{{'t', 'y', 'v', 0}, {'T', 'U', 'V', ' '}}, // Tuvinian -> Tuvin
	// {{'t', 'y', 'z', 0}, {'T', 'Y', 'Z', ' '}}, // Tày
	{{'t', 'z', 'h', 0}, {'M', 'Y', 'N', ' '}}, // Tzeltal -> Mayan
	{{'t', 'z', 'j', 0}, {'M', 'Y', 'N', ' '}}, // Tz'utujil -> Mayan
	{{'t', 'z', 'm', 0}, {'T', 'Z', 'M', ' '}}, // Central Atlas Tamazight -> Tamazight
	{{'t', 'z', 'm', 0}, {'B', 'B', 'R', ' '}}, // Central Atlas Tamazight -> Berber
	{{'t', 'z', 'o', 0}, {'T', 'Z', 'O', ' '}}, // Tzotzil
	{{'t', 'z', 'o', 0}, {'M', 'Y', 'N', ' '}}, // Tzotzil -> Mayan
	{{'u', 'b', 'l', 0}, {'B', 'I', 'K', ' '}}, // Buhi'non Bikol -> Bikol
	// {{'u', 'd', 'i', 0}, {'U', 'D', 'I', ' '}}, // Udi
	// {{'u', 'd', 'm', 0}, {'U', 'D', 'M', ' '}}, // Udmurt
	{{'u', 'g', 0, 0}, {'U', 'Y', 'G', ' '}}, // Uyghur
	{{'u', 'k', 0, 0}, {'U', 'K', 'R', ' '}}, // Ukrainian
	{{'u', 'k', 'i', 0}, {'K', 'U', 'I', ' '}}, // Kui (India)
	{{'u', 'l', 'n', 0}, {'C', 'P', 'P', ' '}}, // Unserdeutsch -> Creoles
	// {{'u', 'm', 'b', 0}, {'U', 'M', 'B', ' '}}, // Umbundu
	{{'u', 'n', 'r', 0}, {'M', 'U', 'N', ' '}}, // Mundari
	{{'u', 'r', 0, 0}, {'U', 'R', 'D', ' '}}, // Urdu
	{{'u', 'r', 'k', 0}, {'M', 'L', 'Y', ' '}}, // Urak Lawoi' -> Malay
	{{'u', 's', 'p', 0}, {'M', 'Y', 'N', ' '}}, // Uspanteco -> Mayan
	{{'u', 'z', 0, 0}, {'U', 'Z', 'B', ' '}}, // Uzbek [macrolanguage]
	{{'u', 'z', 'n', 0}, {'U', 'Z', 'B', ' '}}, // Northern Uzbek -> Uzbek
	{{'u', 'z', 's', 0}, {'U', 'Z', 'B', ' '}}, // Southern Uzbek -> Uzbek
	{{'v', 'a', 'p', 0}, {'Q', 'I', 'N', ' '}}, // Vaiphei -> Chin
	{{'v', 'e', 0, 0}, {'V', 'E', 'N', ' '}}, // Venda
	// {{'v', 'e', 'c', 0}, {'V', 'E', 'C', ' '}}, // Venetian
	{{'v', 'i', 0, 0}, {'V', 'I', 'T', ' '}}, // Vietnamese
	{{'v', 'i', 'c', 0}, {'C', 'P', 'P', ' '}}, // Virgin Islands Creole English -> Creoles
	{{'v', 'i', 't', 0}, {0, 0, 0, 0}}, // Viti != Vietnamese
	{{'v', 'k', 'k', 0}, {'M', 'L', 'Y', ' '}}, // Kaur -> Malay
	{{'v', 'k', 'p', 0}, {'C', 'P', 'P', ' '}}, // Korlai Creole Portuguese -> Creoles
	{{'v', 'k', 't', 0}, {'M', 'L', 'Y', ' '}}, // Tenggarong Kutai Malay -> Malay
	{{'v', 'l', 's', 0}, {'F', 'L', 'E', ' '}}, // Vlaams -> Dutch (Flemish)
	{{'v', 'm', 'w', 0}, {'M', 'A', 'K', ' '}}, // Makhuwa
	{{'v', 'o', 0, 0}, {'V', 'O', 'L', ' '}}, // Volapük
	{{'v', 'r', 'o', 0}, {'V', 'R', 'O', ' '}}, // Võro
	{{'v', 'r', 'o', 0}, {'E', 'T', 'I', ' '}}, // Võro -> Estonian
	{{'v', 's', 'n', 0}, {'S', 'A', 'N', ' '}}, // Vedic Sanskrit -> Sanskrit
	{{'w', 'a', 0, 0}, {'W', 'L', 'N', ' '}}, // Walloon
	{{'w', 'a', 'g', 0}, {0, 0, 0, 0}}, // Wa'ema != Wagdi
	// {{'w', 'a', 'r', 0}, {'W', 'A', 'R', ' '}}, // Waray (Philippines) -> Waray-Waray
	// {{'w', 'b', 'l', 0}, {'W', 'B', 'L', ' '}}, // Wakhi
	{{'w', 'b', 'm', 0}, {'W', 'A', ' ', ' '}}, // Wa
	{{'w', 'b', 'r', 0}, {'W', 'A', 'G', ' '}}, // Wagdi
	{{'w', 'b', 'r', 0}, {'R', 'A', 'J', ' '}}, // Wagdi -> Rajasthani
	// {{'w', 'c', 'i', 0}, {'W', 'C', 'I', ' '}}, // Waci Gbe
	// {{'w', 'd', 't', 0}, {'W', 'D', 'T', ' '}}, // Wendat
	{{'w', 'e', 'a', 0}, {'K', 'R', 'N', ' '}}, // Wewaw -> Karen
	{{'w', 'e', 's', 0}, {'C', 'P', 'P', ' '}}, // Cameroon Pidgin -> Creoles
	{{'w', 'e', 'u', 0}, {'Q', 'I', 'N', ' '}}, // Rawngtu Chin -> Chin
	{{'w', 'l', 'c', 0}, {'C', 'M', 'R', ' '}}, // Mwali Comorian -> Comorian
	{{'w', 'l', 'e', 0}, {'S', 'I', 'G', ' '}}, // Wolane -> Silte Gurage
	{{'w', 'l', 'k', 0}, {'A', 'T', 'H', ' '}}, // Wailaki -> Athapaskan
	{{'w', 'n', 'i', 0}, {'C', 'M', 'R', ' '}}, // Ndzwani Comorian -> Comorian
	{{'w', 'o', 0, 0}, {'W', 'L', 'F', ' '}}, // Wolof
	{{'w', 'r', 'y', 0}, {'M', 'A', 'W', ' '}}, // Merwari -> Marwari
	{{'w', 's', 'g', 0}, {'G', 'O', 'N', ' '}}, // Adilabad Gondi -> Gondi
	// {{'w', 't', 'm', 0}, {'W', 'T', 'M', ' '}}, // Mewati
	{{'w', 'u', 'u', 0}, {'Z', 'H', 'S', ' '}}, // Wu Chinese -> Chinese, Simplified
	{{'w', 'y', 'a', 0}, {'W', 'D', 'T', ' '}}, // Wyandot (retired code) -> Wendat
	{{'w', 'y', 'a', 0}, {'W', 'Y', 'N', ' '}}, // Wyandot (retired code)
	// {{'w', 'y', 'n', 0}, {'W', 'Y', 'N', ' '}}, // Wyandot
	{{'x', 'a', 'l', 0}, {'K', 'L', 'M', ' '}}, // Kalmyk
	{{'x', 'a', 'l', 0}, {'T', 'O', 'D', ' '}}, // Kalmyk -> Todo
	{{'x', 'a', 'n', 0}, {'S', 'E', 'K', ' '}}, // Xamtanga -> Sekota
	{{'x', 'b', 'd', 0}, {0, 0, 0, 0}}, // Bindal != Lü
	{{'x', 'h', 0, 0}, {'X', 'H', 'S', ' '}}, // Xhosa
	// {{'x', 'j', 'b', 0}, {'X', 'J', 'B', ' '}}, // Minjungbal -> Minjangbal
	// {{'x', 'k', 'f', 0}, {'X', 'K', 'F', ' '}}, // Khengkha
	{{'x', 'm', 'g', 0}, {'B', 'M', 'L', ' '}}, // Mengaka -> Bamileke
	{{'x', 'm', 'm', 0}, {'M', 'L', 'Y', ' '}}, // Manado Malay -> Malay
	{{'x', 'm', 'm', 0}, {'C', 'P', 'P', ' '}}, // Manado Malay -> Creoles
	{{'x', 'm', 'v', 0}, {'M', 'L', 'G', ' '}}, // Antankarana Malagasy -> Malagasy
	{{'x', 'm', 'w', 0}, {'M', 'L', 'G', ' '}}, // Tsimihety Malagasy -> Malagasy
	{{'x', 'n', 'j', 0}, {'S', 'X', 'T', ' '}}, // Ngoni (Tanzania) -> Sutu
	{{'x', 'n', 'q', 0}, {'S', 'X', 'T', ' '}}, // Ngoni (Mozambique) -> Sutu
	{{'x', 'n', 'r', 0}, {'D', 'G', 'R', ' '}}, // Kangri -> Dogri (macrolanguage)
	// {{'x', 'o', 'g', 0}, {'X', 'O', 'G', ' '}}, // Soga
	{{'x', 'p', 'e', 0}, {'X', 'P', 'E', ' '}}, // Liberia Kpelle -> Kpelle (Liberia)
	{{'x', 'p', 'e', 0}, {'K', 'P', 'L', ' '}}, // Liberia Kpelle -> Kpelle
	{{'x', 's', 'l', 0}, {'S', 'S', 'L', ' '}}, // South Slavey
	{{'x', 's', 'l', 0}, {'S', 'L', 'A', ' '}}, // South Slavey -> Slavey
	{{'x', 's', 'l', 0}, {'A', 'T', 'H', ' '}}, // South Slavey -> Athapaskan
	{{'x', 's', 't', 0}, {'S', 'I', 'G', ' '}}, // Silt'e (retired code) -> Silte Gurage
	// {{'x', 'u', 'b', 0}, {'X', 'U', 'B', ' '}}, // Betta Kurumba -> Bette Kuruma
	// {{'x', 'u', 'j', 0}, {'X', 'U', 'J', ' '}}, // Jennu Kurumba -> Jennu Kuruma
	{{'x', 'u', 'p', 0}, {'A', 'T', 'H', ' '}}, // Upper Umpqua -> Athapaskan
	{{'x', 'w', 'o', 0}, {'T', 'O', 'D', ' '}}, // Written Oirat -> Todo
	{{'y', 'a', 'j', 0}, {'B', 'A', 'D', '0'}}, // Banda-Yangere -> Banda
	{{'y', 'a', 'k', 0}, {0, 0, 0, 0}}, // Yakama != Sakha
	// {{'y', 'a', 'o', 0}, {'Y', 'A', 'O', ' '}}, // Yao
	// {{'y', 'a', 'p', 0}, {'Y', 'A', 'P', ' '}}, // Yapese
	{{'y', 'b', 'a', 0}, {0, 0, 0, 0}}, // Yala != Yoruba
	{{'y', 'b', 'b', 0}, {'B', 'M', 'L', ' '}}, // Yemba -> Bamileke
	{{'y', 'b', 'd', 0}, {'A', 'R', 'K', ' '}}, // Yangbye (retired code) -> Rakhine
	{{'y', 'c', 'r', 0}, {'C', 'P', 'P', ' '}}, // Yilan Creole -> Creoles
	{{'y', 'd', 'd', 0}, {'J', 'I', 'I', ' '}}, // Eastern Yiddish -> Yiddish
	// {{'y', 'g', 'p', 0}, {'Y', 'G', 'P', ' '}}, // Gepo
	{{'y', 'i', 0, 0}, {'J', 'I', 'I', ' '}}, // Yiddish [macrolanguage]
	{{'y', 'i', 'h', 0}, {'J', 'I', 'I', ' '}}, // Western Yiddish -> Yiddish
	{{'y', 'i', 'm', 0}, {0, 0, 0, 0}}, // Yimchungru Naga != Yi Modern
	// {{'y', 'n', 'a', 0}, {'Y', 'N', 'A', ' '}}, // Aluo
	{{'y', 'o', 0, 0}, {'Y', 'B', 'A', ' '}}, // Yoruba
	{{'y', 'o', 's', 0}, {'Q', 'I', 'N', ' '}}, // Yos (retired code) -> Chin
	{{'y', 'u', 'a', 0}, {'M', 'Y', 'N', ' '}}, // Yucateco -> Mayan
	{{'y', 'u', 'e', 0}, {'Z', 'H', 'H', ' '}}, // Yue Chinese -> Chinese, Traditional, Hong Kong SAR
	// {{'y', 'u', 'f', 0}, {'Y', 'U', 'F', ' '}}, // Havasupai-Walapai-Yavapai
	// {{'y', 'w', 'q', 0}, {'Y', 'W', 'Q', ' '}}, // Wuding-Luquan Yi
	{{'z', 'a', 0, 0}, {'Z', 'H', 'A', ' '}}, // Zhuang [macrolanguage]
	{{'z', 'c', 'h', 0}, {'Z', 'H', 'A', ' '}}, // Central Hongshuihe Zhuang -> Zhuang
	{{'z', 'd', 'j', 0}, {'C', 'M', 'R', ' '}}, // Ngazidja Comorian -> Comorian
	// {{'z', 'e', 'a', 0}, {'Z', 'E', 'A', ' '}}, // Zeeuws -> Zealandic
	{{'z', 'e', 'h', 0}, {'Z', 'H', 'A', ' '}}, // Eastern Hongshuihe Zhuang -> Zhuang
	{{'z', 'e', 'n', 0}, {'B', 'B', 'R', ' '}}, // Zenaga -> Berber
	{{'z', 'g', 'b', 0}, {'Z', 'H', 'A', ' '}}, // Guibei Zhuang -> Zhuang
	{{'z', 'g', 'h', 0}, {'Z', 'G', 'H', ' '}}, // Standard Moroccan Tamazight
	{{'z', 'g', 'h', 0}, {'B', 'B', 'R', ' '}}, // Standard Moroccan Tamazight -> Berber
	{{'z', 'g', 'm', 0}, {'Z', 'H', 'A', ' '}}, // Minz Zhuang -> Zhuang
	{{'z', 'g', 'n', 0}, {'Z', 'H', 'A', ' '}}, // Guibian Zhuang -> Zhuang
	{{'z', 'h', 0, 0}, {'Z', 'H', 'S', ' '}}, // Chinese, Simplified [macrolanguage]
	{{'z', 'h', 'd', 0}, {'Z', 'H', 'A', ' '}}, // Dai Zhuang -> Zhuang
	{{'z', 'h', 'n', 0}, {'Z', 'H', 'A', ' '}}, // Nong Zhuang -> Zhuang
	{{'z', 'k', 'b', 0}, {'K', 'H', 'A', ' '}}, // Koibal (retired code) -> Khakass
	{{'z', 'l', 'j', 0}, {'Z', 'H', 'A', ' '}}, // Liujiang Zhuang -> Zhuang
	{{'z', 'l', 'm', 0}, {'M', 'L', 'Y', ' '}}, // Malay
	{{'z', 'l', 'n', 0}, {'Z', 'H', 'A', ' '}}, // Lianshan Zhuang -> Zhuang
	{{'z', 'l', 'q', 0}, {'Z', 'H', 'A', ' '}}, // Liuqian Zhuang -> Zhuang
	{{'z', 'm', 'i', 0}, {'M', 'L', 'Y', ' '}}, // Negeri Sembilan Malay -> Malay
	{{'z', 'm', 'z', 0}, {'B', 'A', 'D', '0'}}, // Mbandja -> Banda
	{{'z', 'n', 'd', 0}, {0, 0, 0, 0}}, // Zande [collection] != Zande
	{{'z', 'n', 'e', 0}, {'Z', 'N', 'D', ' '}}, // Zande
	{{'z', 'o', 'm', 0}, {'Q', 'I', 'N', ' '}}, // Zou -> Chin
	{{'z', 'q', 'e', 0}, {'Z', 'H', 'A', ' '}}, // Qiubei Zhuang -> Zhuang
	{{'z', 's', 'm', 0}, {'M', 'L', 'Y', ' '}}, // Standard Malay -> Malay
	{{'z', 'u', 0, 0}, {'Z', 'U', 'L', ' '}}, // Zulu
	{{'z', 'u', 'm', 0}, {'L', 'R', 'C', ' '}}, // Kumzari -> Luri
	{{'z', 'y', 'b', 0}, {'Z', 'H', 'A', ' '}}, // Yongbei Zhuang -> Zhuang
	{{'z', 'y', 'g', 0}, {'Z', 'H', 'A', ' '}}, // Yang Zhuang -> Zhuang
	{{'z', 'y', 'j', 0}, {'Z', 'H', 'A', ' '}}, // Youjiang Zhuang -> Zhuang
	{{'z', 'y', 'n', 0}, {'Z', 'H', 'A', ' '}}, // Yongnan Zhuang -> Zhuang
	{{'z', 'y', 'p', 0}, {'Q', 'I', 'N', ' '}}, // Zyphe Chin -> Chin
	// {{'z', 'z', 'a', 0}, {'Z', 'Z', 'A', ' '}}, // Zazaki [macrolanguage]
	{{'z', 'z', 'j', 0}, {'Z', 'H', 'A', ' '}}, // Zuojiang Zhuang -> Zhuang
}

// Converts a multi-subtag BCP 47 language tag to language tags.
@(private)
tags_from_complex_language :: proc(language: string, tags: ^Three_Tags) -> bool {
	if subtag_matches(language, "-fonnapa") {
		// Undetermined; North American Phonetic Alphabet
		small_array.append(tags, {'A', 'P', 'P', 'H'}) // Phonetic transcription—Americanist conventions
		return true
	}
	if subtag_matches(language, "-polyton") {
		// Modern Greek (1453-); Polytonic Greek
		small_array.append(tags, {'P', 'G', 'R', ' '}) // Polytonic Greek
		return true
	}
	if subtag_matches(language, "-arevmda") {
		// Armenian; Western Armenian (retired code)
		small_array.append(tags, {'H', 'Y', 'E', ' '}) // Armenian
		return true
	}
	if subtag_matches(language, "-provenc") {
		// Occitan (post 1500); Provençal
		small_array.append(tags, {'P', 'R', 'O', ' '}) // Provençal / Old Provençal
		return true
	}
	if subtag_matches(language, "-fonipa") {
		// Undetermined; International Phonetic Alphabet
		small_array.append(tags, {'I', 'P', 'P', 'H'}) // Phonetic transcription—IPA conventions
		return true
	}
	if subtag_matches(language, "-fonupa") {
		// Undetermined; Uralic Phonetic Alphabet
		small_array.append(tags, {'U', 'P', 'P', 'H'}) // Uralic Phonetic Alphabet
		return true
	}
	if subtag_matches(language, "-geok") {
		// Undetermined; Khutsuri (Asomtavruli and Nuskhuri)
		small_array.append(tags, {'K', 'G', 'E', ' '}) // Khutsuri Georgian
		return true
	}
	if subtag_matches(language, "-syre") {
		// Undetermined; Syriac (Estrangelo variant)
		small_array.append(tags, {'S', 'Y', 'R', 'E'}) // Syriac, Estrangela script-variant (equivalent to ISO 15924 'Syre')
		return true
	}
	if subtag_matches(language, "-syrj") {
		// Undetermined; Syriac (Western variant)
		small_array.append(tags, {'S', 'Y', 'R', 'J'}) // Syriac, Western script-variant (equivalent to ISO 15924 'Syrj')
		return true
	}
	if subtag_matches(language, "-syrn") {
		// Undetermined; Syriac (Eastern variant)
		small_array.append(tags, {'S', 'Y', 'R', 'N'}) // Syriac, Eastern script-variant (equivalent to ISO 15924 'Syrn')
		return true
	}
	// The caller never passes an empty string.
	switch language[0] {
	case 'a':
		if language[1:] == "rt-lojban" {
			// Lojban (retired code)
			small_array.append(tags, {'J', 'B', 'O', ' '}) // Lojban
			return true
		}
	case 'c':
		if lang_matches(language[1:], "do-hant-hk") {
			// Min Dong Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "do-hant-mo") {
			// Min Dong Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "jy-hant-hk") {
			// Jinyu Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "jy-hant-mo") {
			// Jinyu Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "mn-hant-hk") {
			// Mandarin Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "mn-hant-mo") {
			// Mandarin Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "np-hant-hk") {
			// Northern Ping Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "np-hant-mo") {
			// Northern Ping Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "px-hant-hk") {
			// Pu-Xian Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "px-hant-mo") {
			// Pu-Xian Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "sp-hant-hk") {
			// Southern Ping Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "sp-hant-mo") {
			// Southern Ping Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "zh-hant-hk") {
			// Huizhou Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "zh-hant-mo") {
			// Huizhou Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "zo-hant-hk") {
			// Min Zhong Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "zo-hant-mo") {
			// Min Zhong Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "do-hans") {
			// Min Dong Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "do-hant") {
			// Min Dong Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if lang_matches(language[1:], "jy-hans") {
			// Jinyu Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "jy-hant") {
			// Jinyu Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if lang_matches(language[1:], "mn-hans") {
			// Mandarin Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "mn-hant") {
			// Mandarin Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if lang_matches(language[1:], "np-hans") {
			// Northern Ping Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "np-hant") {
			// Northern Ping Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if lang_matches(language[1:], "px-hans") {
			// Pu-Xian Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "px-hant") {
			// Pu-Xian Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if lang_matches(language[1:], "sp-hans") {
			// Southern Ping Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "sp-hant") {
			// Southern Ping Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if lang_matches(language[1:], "zh-hans") {
			// Huizhou Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "zh-hant") {
			// Huizhou Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if lang_matches(language[1:], "zo-hans") {
			// Min Zhong Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "zo-hant") {
			// Min Zhong Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "do-", 3) && subtag_matches(language, "-hk") {
			// Min Dong Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "do-", 3) && subtag_matches(language, "-mo") {
			// Min Dong Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "do-", 3) && subtag_matches(language, "-tw") {
			// Min Dong Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "jy-", 3) && subtag_matches(language, "-hk") {
			// Jinyu Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "jy-", 3) && subtag_matches(language, "-mo") {
			// Jinyu Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "jy-", 3) && subtag_matches(language, "-tw") {
			// Jinyu Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "mn-", 3) && subtag_matches(language, "-hk") {
			// Mandarin Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "mn-", 3) && subtag_matches(language, "-mo") {
			// Mandarin Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "mn-", 3) && subtag_matches(language, "-tw") {
			// Mandarin Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "np-", 3) && subtag_matches(language, "-hk") {
			// Northern Ping Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "np-", 3) && subtag_matches(language, "-mo") {
			// Northern Ping Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "np-", 3) && subtag_matches(language, "-tw") {
			// Northern Ping Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "px-", 3) && subtag_matches(language, "-hk") {
			// Pu-Xian Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "px-", 3) && subtag_matches(language, "-mo") {
			// Pu-Xian Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "px-", 3) && subtag_matches(language, "-tw") {
			// Pu-Xian Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "sp-", 3) && subtag_matches(language, "-hk") {
			// Southern Ping Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "sp-", 3) && subtag_matches(language, "-mo") {
			// Southern Ping Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "sp-", 3) && subtag_matches(language, "-tw") {
			// Southern Ping Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "zh-", 3) && subtag_matches(language, "-hk") {
			// Huizhou Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "zh-", 3) && subtag_matches(language, "-mo") {
			// Huizhou Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "zh-", 3) && subtag_matches(language, "-tw") {
			// Huizhou Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "zo-", 3) && subtag_matches(language, "-hk") {
			// Min Zhong Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "zo-", 3) && subtag_matches(language, "-mo") {
			// Min Zhong Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "zo-", 3) && subtag_matches(language, "-tw") {
			// Min Zhong Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
	case 'g':
		if lang_matches(language[1:], "an-hant-hk") {
			// Gan Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "an-hant-mo") {
			// Gan Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "an-hans") {
			// Gan Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "an-hant") {
			// Gan Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if lang_matches(language[1:], "a-latg") {
			// Irish; Latin (Gaelic variant)
			small_array.append(tags, {'I', 'R', 'T', ' '}) // Irish Traditional
			return true
		}
		if strncmp(language[1:], "an-", 3) && subtag_matches(language, "-hk") {
			// Gan Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "an-", 3) && subtag_matches(language, "-mo") {
			// Gan Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "an-", 3) && subtag_matches(language, "-tw") {
			// Gan Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
	case 'h':
		if lang_matches(language[1:], "ak-hant-hk") {
			// Hakka Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "ak-hant-mo") {
			// Hakka Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "nm-hant-hk") {
			// Hainanese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "nm-hant-mo") {
			// Hainanese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "sn-hant-hk") {
			// Xiang Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "sn-hant-mo") {
			// Xiang Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "ak-hans") {
			// Hakka Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "ak-hant") {
			// Hakka Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if lang_matches(language[1:], "nm-hans") {
			// Hainanese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "nm-hant") {
			// Hainanese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if lang_matches(language[1:], "sn-hans") {
			// Xiang Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "sn-hant") {
			// Xiang Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "ak-", 3) && subtag_matches(language, "-hk") {
			// Hakka Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "ak-", 3) && subtag_matches(language, "-mo") {
			// Hakka Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "ak-", 3) && subtag_matches(language, "-tw") {
			// Hakka Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "nm-", 3) && subtag_matches(language, "-hk") {
			// Hainanese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "nm-", 3) && subtag_matches(language, "-mo") {
			// Hainanese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "nm-", 3) && subtag_matches(language, "-tw") {
			// Hainanese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "sn-", 3) && subtag_matches(language, "-hk") {
			// Xiang Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "sn-", 3) && subtag_matches(language, "-mo") {
			// Xiang Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "sn-", 3) && subtag_matches(language, "-tw") {
			// Xiang Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
	case 'i':
		if language[1:] == "-navajo" {
			// Navajo (retired code)
			small_array.append(
				tags,
				{'N', 'A', 'V', ' '}, // Navajo
				{'A', 'T', 'H', ' '}, // Athapaskan
			)
			return true
		}
		if language[1:] == "-hak" {
			// Hakka (retired code)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if language[1:] == "-lux" {
			// Luxembourgish (retired code)
			small_array.append(tags, {'L', 'T', 'Z', ' '}) // Luxembourgish
			return true
		}
	case 'l':
		if lang_matches(language[1:], "uh-hant-hk") {
			// Leizhou Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "uh-hant-mo") {
			// Leizhou Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "uh-hans") {
			// Leizhou Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "uh-hant") {
			// Leizhou Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if lang_matches(language[1:], "zh-hans") {
			// Literary Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if strncmp(language[1:], "uh-", 3) && subtag_matches(language, "-hk") {
			// Leizhou Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "uh-", 3) && subtag_matches(language, "-mo") {
			// Leizhou Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "uh-", 3) && subtag_matches(language, "-tw") {
			// Leizhou Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
	case 'm':
		if lang_matches(language[1:], "np-hant-hk") {
			// Min Bei Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "np-hant-mo") {
			// Min Bei Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "np-hans") {
			// Min Bei Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "np-hant") {
			// Min Bei Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "np-", 3) && subtag_matches(language, "-hk") {
			// Min Bei Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "np-", 3) && subtag_matches(language, "-mo") {
			// Min Bei Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "np-", 3) && subtag_matches(language, "-tw") {
			// Min Bei Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "nw-", 3) && subtag_matches(language, "-th") {
			// Mon; Thailand
			small_array.append(tags, {'M', 'O', 'N', 'T'}) // Thailand Mon
			return true
		}
	case 'n':
		if lang_matches(language[1:], "an-hant-hk") {
			// Min Nan Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "an-hant-mo") {
			// Min Nan Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "an-hans") {
			// Min Nan Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "an-hant") {
			// Min Nan Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "an-", 3) && subtag_matches(language, "-hk") {
			// Min Nan Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "an-", 3) && subtag_matches(language, "-mo") {
			// Min Nan Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "an-", 3) && subtag_matches(language, "-tw") {
			// Min Nan Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if language[1:] == "o-bok" {
			// Norwegian Bokmal (retired code)
			small_array.append(tags, {'N', 'O', 'R', ' '}) // Norwegian
			return true
		}
		if language[1:] == "o-nyn" {
			// Norwegian Nynorsk (retired code)
			small_array.append(tags, {'N', 'Y', 'N', ' '}) // Norwegian Nynorsk (Nynorsk, Norwegian)
			return true
		}
	case 'r':
		if strncmp(language[1:], "o-", 2) && subtag_matches(language, "-md") {
			// Romanian; Moldova
			small_array.append(
				tags,
				{'M', 'O', 'L', ' '}, // Moldavian
				{'R', 'O', 'M', ' '}, // Romanian
			)
			return true
		}
	case 's':
		if lang_matches(language[1:], "jc-hant-hk") {
			// Shaojiang Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "jc-hant-mo") {
			// Shaojiang Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "jc-hans") {
			// Shaojiang Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "jc-hant") {
			// Shaojiang Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "jc-", 3) && subtag_matches(language, "-hk") {
			// Shaojiang Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "jc-", 3) && subtag_matches(language, "-mo") {
			// Shaojiang Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "jc-", 3) && subtag_matches(language, "-tw") {
			// Shaojiang Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
	case 'w':
		if lang_matches(language[1:], "uu-hant-hk") {
			// Wu Chinese; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "uu-hant-mo") {
			// Wu Chinese; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if lang_matches(language[1:], "uu-hans") {
			// Wu Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "uu-hant") {
			// Wu Chinese; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if strncmp(language[1:], "uu-", 3) && subtag_matches(language, "-hk") {
			// Wu Chinese; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "uu-", 3) && subtag_matches(language, "-mo") {
			// Wu Chinese; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "uu-", 3) && subtag_matches(language, "-tw") {
			// Wu Chinese; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
	case 'y':
		if lang_matches(language[1:], "ue-hans") {
			// Yue Chinese; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
	case 'z':
		if lang_matches(language[1:], "h-hant-hk") {
			// Chinese [macrolanguage]; Han (Traditional variant); Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if lang_matches(language[1:], "h-hant-mo") {
			// Chinese [macrolanguage]; Han (Traditional variant); Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if language[1:] == "h-min-nan" {
			// Minnan, Hokkien, Amoy, Taiwanese, Southern Min, Southern Fujian, Hoklo, Southern Fukien, Ho-lo (retired code)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "h-hans") {
			// Chinese [macrolanguage]; Han (Simplified variant)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if lang_matches(language[1:], "h-hant") {
			// Chinese [macrolanguage]; Han (Traditional variant)
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
		if language[1:] == "h-min" {
			// Min, Fuzhou, Hokkien, Amoy, or Taiwanese (retired code)
			small_array.append(tags, {'Z', 'H', 'S', ' '}) // Chinese, Simplified
			return true
		}
		if strncmp(language[1:], "h-", 2) && subtag_matches(language, "-hk") {
			// Chinese [macrolanguage]; Hong Kong
			small_array.append(tags, {'Z', 'H', 'H', ' '}) // Chinese, Traditional, Hong Kong SAR
			return true
		}
		if strncmp(language[1:], "h-", 2) && subtag_matches(language, "-mo") {
			// Chinese [macrolanguage]; Macao
			small_array.append(
				tags,
				{'Z', 'H', 'T', 'M'}, // Chinese, Traditional, Macao SAR
				{'Z', 'H', 'H', ' '}, // Chinese, Traditional, Hong Kong SAR
			)
			return true
		}
		if strncmp(language[1:], "h-", 2) && subtag_matches(language, "-tw") {
			// Chinese [macrolanguage]; Taiwan, Province of China
			small_array.append(tags, {'Z', 'H', 'T', ' '}) // Chinese, Traditional
			return true
		}
	}
	return false
}
