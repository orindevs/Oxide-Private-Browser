// Country names for the Tor Home exit line. Common Tor relay countries only. A code that is not
// listed is shown as its two letters, so nothing is invented.
const Map<String, String> kTorCountryNames = {
  'at': 'Austria', 'ae': 'United Arab Emirates', 'ar': 'Argentina', 'au': 'Australia', 'be': 'Belgium',
  'bg': 'Bulgaria', 'br': 'Brazil', 'ca': 'Canada', 'ch': 'Switzerland', 'cl': 'Chile', 'cz': 'Czechia',
  'de': 'Germany', 'dk': 'Denmark', 'ee': 'Estonia', 'es': 'Spain', 'fi': 'Finland', 'fr': 'France',
  'gb': 'United Kingdom', 'gr': 'Greece', 'hk': 'Hong Kong', 'hr': 'Croatia', 'hu': 'Hungary', 'id': 'Indonesia',
  'ie': 'Ireland', 'il': 'Israel', 'in': 'India', 'is': 'Iceland', 'it': 'Italy', 'jp': 'Japan', 'ke': 'Kenya',
  'kr': 'South Korea', 'lt': 'Lithuania', 'lu': 'Luxembourg', 'lv': 'Latvia', 'md': 'Moldova', 'mx': 'Mexico',
  'my': 'Malaysia', 'nl': 'Netherlands', 'no': 'Norway', 'nz': 'New Zealand', 'pl': 'Poland', 'pt': 'Portugal',
  'ro': 'Romania', 'rs': 'Serbia', 'ru': 'Russia', 'se': 'Sweden', 'sg': 'Singapore', 'si': 'Slovenia',
  'sk': 'Slovakia', 'th': 'Thailand', 'tr': 'Turkey', 'tw': 'Taiwan', 'ua': 'Ukraine', 'us': 'United States',
  'vn': 'Vietnam', 'za': 'South Africa',
};

/// The English name for a two-letter code, or the code in upper case when it is not listed.
String torCountryName(String code) => kTorCountryNames[code.toLowerCase()] ?? code.toUpperCase();
