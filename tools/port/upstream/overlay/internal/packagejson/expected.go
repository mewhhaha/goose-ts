package packagejson

import "github.com/microsoft/TypeScript/tsc/internal/json"

type Expected[T any] struct {
	actualJSONType string
	Null           bool
	Valid          bool
	Value          T
}

// read stores a member of a package.json object. A repeated member overwrites the type but adds to an object value, as
// decoding twice into one Go value does.
func (e *Expected[T]) read(value *json.Value, decode func(value *json.Value, target *T) bool) {
	if value.Kind == json.Null {
		*e = Expected[T]{Null: true, actualJSONType: "null"}
		return
	}
	if decode(value, &e.Value) {
		e.Valid = true
	}
	switch value.Kind {
	case json.String:
		e.actualJSONType = "string"
	case json.Boolean:
		e.actualJSONType = "boolean"
	case json.Array:
		e.actualJSONType = "array"
	case json.Object:
		e.actualJSONType = "object"
	default:
		e.actualJSONType = "number"
	}
}

func (e *Expected[T]) IsPresent() bool {
	return e.actualJSONType != ""
}

func (e *Expected[T]) GetValue() (value T, ok bool) {
	return e.Value, e.Valid
}

func (e *Expected[T]) IsValid() bool {
	return e.Valid
}

func (e *Expected[T]) ExpectedJSONType() string {
	switch any(e.Value).(type) {
	case string:
		return "string"
	case bool:
		return "boolean"
	case []string:
		return "array"
	case map[string]string:
		return "object"
	default:
		return "unknown"
	}
}

func (e *Expected[T]) ActualJSONType() string {
	return e.actualJSONType
}

func decodeString(value *json.Value, target *string) bool {
	if value.Kind != json.String && value.Kind != json.Null {
		return false
	}
	*target = value.Text
	return true
}

func decodeBool(value *json.Value, target *bool) bool {
	if value.Kind != json.Boolean && value.Kind != json.Null {
		return false
	}
	*target = value.Bool
	return true
}

func decodeStrings(value *json.Value, target *[]string) bool {
	if value.Kind != json.Array {
		return false
	}
	strings := make([]string, len(value.Elements))
	*target = strings
	for i, element := range value.Elements {
		if !decodeString(element, &strings[i]) {
			*target = strings[:i+1]
			return false
		}
	}
	return true
}

func decodeStringMap(value *json.Value, target *map[string]string) bool {
	if value.Kind != json.Object {
		return false
	}
	if *target == nil {
		*target = make(map[string]string, len(value.Members))
	}
	members := value.UniqueMembers()
	for _, member := range members {
		text := (*target)[member.Name]
		ok := decodeString(member.Value, &text)
		(*target)[member.Name] = text
		if !ok {
			return false
		}
	}
	return len(members) == len(value.Members)
}
