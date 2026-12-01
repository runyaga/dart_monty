/// The Python import and call shared by process and browser acceptance.
const weatherSource = 'from weather import weather_current\nweather_current()';

/// Independent exact weather expectations for each configuration.
const weatherExpectations = <String, Map<String, Object?>>{
  'Oslo': {
    'city': 'Oslo',
    'units': 'celsius',
    'condition': 'rain',
    'temperature': 9,
  },
  'Kyoto': {
    'city': 'Kyoto',
    'units': 'celsius',
    'condition': 'rain',
    'temperature': 9,
  },
};
