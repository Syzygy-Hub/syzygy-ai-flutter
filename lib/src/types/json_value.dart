import 'dart:convert';

/// A JSON value.
sealed class JsonValue {
  const JsonValue();

  /// Parses JSON text. Throws [FormatException] when [source] is not valid JSON.
  static JsonValue parse(String source) => JsonValue.from(jsonDecode(source));

  /// Converts `null`, `bool`, `num`, `String`, `List`, `Map` or [JsonValue].
  /// Throws [ArgumentError] for any other type.
  static JsonValue from(Object? value) {
    if (value == null) return const JsonNull();
    if (value is JsonValue) return value;
    if (value is bool) return JsonBool(value);
    if (value is num) return JsonNumber(value.toDouble());
    if (value is String) return JsonString(value);
    if (value is List) return JsonArray(value.map(JsonValue.from).toList());
    if (value is Map) return JsonObject.from(value.cast<String, Object?>());
    throw ArgumentError.value(value, 'value', 'Not a JSON value');
  }

  /// The plain Dart form. Whole numbers become `int`; `NaN` and infinity
  /// become `null`.
  Object? toDart() => switch (this) {
        JsonNull() => null,
        JsonBool(value: final v) => v,
        JsonNumber(value: final v) => _number(v),
        JsonString(value: final v) => v,
        JsonArray(value: final v) => [for (final e in v) e.toDart()],
        JsonObject(value: final v) => <String, Object?>{
            for (final e in v.entries) e.key: e.value.toDart(),
          },
      };

  /// Compact JSON text. Whole numbers are written without `.0`.
  String stringify() => jsonEncode(toDart());

  String? get stringValue => switch (this) {
        JsonString(value: final v) => v,
        _ => null,
      };

  double? get numberValue => switch (this) {
        JsonNumber(value: final v) => v,
        _ => null,
      };

  /// The number as an `int`, or null when it is not a whole number.
  int? get intValue => switch (this) {
        JsonNumber(value: final v)
            when v.isFinite && v == v.truncateToDouble() =>
          v.toInt(),
        _ => null,
      };

  bool? get boolValue => switch (this) {
        JsonBool(value: final v) => v,
        _ => null,
      };

  List<JsonValue>? get arrayValue => switch (this) {
        JsonArray(value: final v) => v,
        _ => null,
      };

  Map<String, JsonValue>? get objectValue => switch (this) {
        JsonObject(value: final v) => v,
        _ => null,
      };

  static Object? _number(double v) {
    if (!v.isFinite) return null;
    // Above 2^53 a double no longer holds every integer exactly.
    if (v == v.truncateToDouble() && v.abs() <= 9007199254740992.0) {
      return v.toInt();
    }
    return v;
  }
}

final class JsonNull extends JsonValue {
  const JsonNull();
}

final class JsonBool extends JsonValue {
  const JsonBool(this.value);
  final bool value;
}

final class JsonNumber extends JsonValue {
  const JsonNumber(this.value);
  final double value;
}

final class JsonString extends JsonValue {
  const JsonString(this.value);
  final String value;
}

final class JsonArray extends JsonValue {
  const JsonArray(this.value);
  final List<JsonValue> value;
}

final class JsonObject extends JsonValue {
  const JsonObject(this.value);

  /// Builds an object from plain Dart values.
  factory JsonObject.from(Map<String, Object?> map) => JsonObject({
        for (final e in map.entries) e.key: JsonValue.from(e.value),
      });

  final Map<String, JsonValue> value;
}

typedef JsonMap = Map<String, JsonValue>;
