package formal

// Quint's integers are unbounded. Keep the token text from the strict JSON
// tokenizer instead of converting integers through a machine number.
import "core:encoding/json"
import "core:strings"

Quint_Number :: distinct string
Quint_Null :: struct {}
Quint_Object :: distinct map[string]Quint_JSON
Quint_Array :: distinct [dynamic]Quint_JSON
Quint_JSON :: union {Quint_Null, bool, string, Quint_Number, Quint_Object, Quint_Array}

@(private)
Quint_JSON_Reader :: struct {
	lexer: json.Tokenizer,
	current: json.Token,
	error: json.Error,
}

@(private)
quint_json_next :: proc(reader: ^Quint_JSON_Reader) {
	reader.current, reader.error = json.get_token(&reader.lexer)
}

@(private)
quint_json_string :: proc(token: json.Token) -> (string, bool) {
	if strings.index_byte(token.text, '\\') < 0 {
		return token.text[1:len(token.text)-1], true
	}
	value, err := json.parse(token.text, .JSON)
	if err != nil {return "", false}
	return value.(string)
}

@(private)
quint_json_value :: proc(reader: ^Quint_JSON_Reader, depth: int) -> (Quint_JSON, bool) {
	if depth > 256 || reader.error != nil {return nil, false}
	t := reader.current
	quint_json_next(reader)
	switch t.kind {
	case .Null: return Quint_Null{}, true
	case .True: return true, true
	case .False: return false, true
	case .Integer, .Float: return Quint_Number(t.text), true
	case .String:
		value, ok := quint_json_string(t)
		return value, ok
	case .Open_Brace:
		object := make(Quint_Object)
		if reader.current.kind == .Close_Brace {
			quint_json_next(reader)
			return object, true
		}
		for reader.current.kind == .String && reader.error == nil {
			key, valid := quint_json_string(reader.current)
			if !valid || key in object {return nil, false}
			quint_json_next(reader)
			if reader.current.kind != .Colon {return nil, false}
			quint_json_next(reader)
			value, ok := quint_json_value(reader, depth+1)
			if !ok {return nil, false}
			object[key] = value
			if reader.current.kind == .Close_Brace {
				quint_json_next(reader)
				return object, true
			}
			if reader.current.kind != .Comma {break}
			quint_json_next(reader)
		}
	case .Open_Bracket:
		array := make(Quint_Array)
		if reader.current.kind == .Close_Bracket {
			quint_json_next(reader)
			return array, true
		}
		for {
			value, ok := quint_json_value(reader, depth+1)
			if !ok {return nil, false}
			append(&array, value)
			if reader.current.kind == .Close_Bracket {
				quint_json_next(reader)
				return array, true
			}
			if reader.current.kind != .Comma {break}
			quint_json_next(reader)
		}
	case .Invalid, .EOF, .Infinity, .NaN, .Ident, .Colon, .Comma, .Close_Brace, .Close_Bracket:
	}
	return nil, false
}

@(private)
quint_json_parse :: proc(text: string) -> (Quint_Object, bool) {
	reader := Quint_JSON_Reader{lexer = json.make_tokenizer(text, .JSON, true)}
	quint_json_next(&reader)
	value, parsed := quint_json_value(&reader, 0)
	if !parsed || reader.current.kind != .EOF || reader.error != .EOF {return nil, false}
	return value.(Quint_Object)
}

@(private)
qstr :: proc(object: Quint_Object, key: string) -> string {
	return object[key].(string) or_else ""
}

@(private)
qnum :: proc(object: Quint_Object, key: string) -> string {
	return string(object[key].(Quint_Number) or_else "")
}
