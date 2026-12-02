// Keep the declaring module's generic bindings while following the component's props.
// Field names are program-wide source spans. Type syntax stays local to the declaration.
struct JsxCollectionField {
    name: Span,
    annotation: TypeView,
    element_parameter: i32 = -1,
}

recursive fn collect_jsx_collection_fields(program: Program&, checker: Checker&, source: const u8[:], offset: i64,
                                            input: TypeView, bindings: TypeViewBinding[>..<]&,
                                            fields: JsxCollectionField[>..<]&, path: Span[:], depth: i64 = 0, keys_only: bool = false) -> bool {
    if depth == path.len { return false; }
    let view = resolve_type_view(checker, source, input, bindings);
    if view.syntax.start >= view.syntax.end { return !keys_only; }
    for active in path[..depth] { if active == view.syntax { return false; } }
    path[depth] = view.syntax;
    let nodes = checker.type_members;
    let root .= nodes[view.syntax.start];
    if root.end < view.syntax.end {
        var pos = view.syntax.start;
        while pos < view.syntax.end {
            let part .= nodes[pos];
            if keys_only && pos != view.syntax.start && !part.intersection { return false; }
            if !collect_jsx_collection_fields(program, checker, source, offset, type_view_slice(view, pos, part.end),
                                               bindings, fields, path, depth + 1, keys_only) { return false; }
            pos = part.end;
        }
        return true;
    }
    if root.keyof || root.base_end != root.end { return !keys_only; }
    var body = view;
    if root.kind == TypeSyntaxKind.Object { body.syntax.start += 1; }
    else {
        if root.kind != TypeSyntaxKind.Generic && root.kind != TypeSyntaxKind.Name && root.kind != TypeSyntaxKind.Qualified { return !keys_only; }
        let operand = property_utility_operand(checker, source, view.syntax, true);
        if operand.start < operand.end {
            let base = type_view_slice(view, operand.start, operand.end);
            let first = fields.len;
            if !collect_jsx_collection_fields(program, checker, source, offset, base, bindings, fields, path, depth + 1, keys_only) { return false; }
            if operand.end < view.syntax.end {
                let keys = resolve_type_view(checker, source, type_argument_view(checker, view, 1), bindings);
                let pick = spells(source, root.token, "Pick");
                let keys_start = fields.len;
                if !jsx_collection_keys(program, checker, source, offset, keys, bindings, fields, Span { start: first, end: keys_start }, path, depth + 1) { return false; }
                var kept = first;
                for i in first..keys_start {
                    let name = fields[i].name;
                    var listed = false;
                    for &key in fields[keys_start..] {
                        if same_projection_text(program, name, key.name) { listed = true; break; }
                    }
                    if listed == pick {
                        fields[kept] = fields[i];
                        kept += 1;
                    }
                }
                while fields.len > kept { fields.pop(); }
            }
            return true;
        }
        let target = type_view_declaration(checker, source, view);
        if target < 0 {
            if keys_only { return false; }
            let imported .= imported_named_type(checker, source, view.syntax, true);
            for &field in program.object_callbacks[imported.callbacks.start..imported.callbacks.end] {
                if contains(program.jsx_collection_queries, program.sources[field.name.start..field.name.end]) {
                    fields.push(JsxCollectionField { name: field.name, annotation: type_view_slice(view, 0, 0) });
                }
            }
            return true;
        }
        if !checker.declarations[target].interface_type { return !keys_only; }
        body = bind_type_view(checker, view, target, bindings);
    }
    var i = body.syntax.start;
    while i < body.syntax.end {
        let field .= nodes[i];
        let start = i;
        i = field.end;
        if field.kind == TypeSyntaxKind.ObjectProperty {
            let name = projected_member_span(offset, field.token);
            if !contains(program.jsx_collection_queries, program.sources[name.start..name.end]) { continue; }
            let annotation = type_view_slice(body, start + 1, field.end);
            if keys_only || !field.optional || !bare_view_name(checker, source, annotation, "never") {
                fields.push(JsxCollectionField { name: name, annotation: annotation });
            }
        } else if keys_only && field.kind == TypeSyntaxKind.IndexSignature { return false; }
        else if field.kind == TypeSyntaxKind.Name || field.kind == TypeSyntaxKind.Qualified || field.kind == TypeSyntaxKind.Generic {
            if !collect_jsx_collection_fields(program, checker, source, offset, type_view_slice(body, start, i), bindings, fields, path, depth + 1, keys_only) { return false; }
        }
    }
    return true;
}

// keyof a generic object can select a finite set of names even when its field types depend on T.
recursive fn jsx_collection_keys(program: Program&, checker: Checker&, source: const u8[:], offset: i64, keys: TypeView,
                                 bindings: TypeViewBinding[>..<]&, fields: JsxCollectionField[>..<]&, candidates: Span,
                                 path: Span[:], depth: i64) -> bool {
    if keys.syntax.start >= keys.syntax.end || depth >= path.len { return false; }
    var i = keys.syntax.start;
    while i < keys.syntax.end {
        let key .= checker.type_members[i];
        if key.base_end != key.end || key.end <= i || key.end > keys.syntax.end || (i != keys.syntax.start && key.intersection) { return false; }
        if key.keyof && (key.kind == TypeSyntaxKind.Generic || key.kind == TypeSyntaxKind.Qualified) {
            let operand = type_view_slice(keys, i, key.end);
            let target = type_view_declaration(checker, source, operand);
            if target < 0 || !checker.declarations[target].alias || checker.declarations[target].interface_type { return false; }
            let body = bind_type_view(checker, operand, target, bindings);
            if !collect_jsx_collection_fields(program, checker, source, offset, body, bindings, fields, path, depth, true) { return false; }
        } else {
            for i_field in candidates.start..candidates.end {
                let field = fields[i_field];
                let name = program.sources[field.name.start..field.name.end];
                let presence = projected_key_constituent(checker, source, i, name, 12);
                if presence == PropertyPresence.Unknown { return false; }
                if presence == PropertyPresence.Present { fields.push(field); }
            }
        }
        i = key.end;
    }
    return true;
}

fn publish_jsx_collection(program: Program&, checker: Checker&, source: const u8[:], file: i64,
                          member: const ModuleExport&, signature: CallableAnnotation, declared: bool) {
    if signature.generic_count == 0 || signature.parameters.start >= signature.parameters.end ||
       program.jsx_collection_queries.count == 0 || member.parameter_start < 0 { return; }
    let props, next = required_object_parameter(checker, source, signature.parameters.start, declared);
    if props.start >= props.end || next != signature.parameters.end { return; }
    let owner = member.value_origin - checker.declaration_base;
    var bindings: TypeViewBinding[>..<] = [];
    let view = generic_parameter_view(checker, owner, props, signature.generics.start, signature.generic_count, bindings);
    publish_jsx_collection_view(program, checker, source, file, member, view, bindings, signature.generic_count);
}

fn jsx_collection_element(checker: Checker&, source: const u8[:], input: TypeView,
                          bindings: TypeViewBinding[>..<]&) -> TypeView {
    var view = resolve_type_view(checker, source, input, bindings);
    let nonnull = nonnull_union_constituent(checker, source, view.syntax);
    if nonnull.start < nonnull.end { view = resolve_type_view(checker, source, type_view_slice(view, nonnull.start, nonnull.end), bindings); }
    if projection_builtin(checker, source, view, "Readonly", 1) {
        view = resolve_type_view(checker, source, type_argument_view(checker, view, 0), bindings);
    }
    if projection_builtin(checker, source, view, "ArrayLike", 1) {
        return resolve_type_view(checker, source, type_argument_view(checker, view, 0), bindings);
    }
    let array = inference_projection(checker, source, checker.type_members, view.syntax.start, view.syntax.end);
    if array.kind == InferenceShapeKind.Array || array.kind == InferenceShapeKind.ReadonlyArray {
        return resolve_type_view(checker, source, type_view_slice(view, array.start, array.end), bindings);
    }
    return TypeView { syntax: Span { start: 0, end: 0 }, owner: input.owner };
}

fn publish_jsx_collection_view(program: Program&, checker: Checker&, source: const u8[:], file: i64,
                               member: const ModuleExport&, view: TypeView, bindings: TypeViewBinding[>..<]&, count: i64) {
    let offset = program.parsed[file].source.start;
    var fields: JsxCollectionField[>..<] = [];
    var path: Span[24] = default<Span[24]>();
    if !collect_jsx_collection_fields(program, checker, source, offset, view, bindings, fields, path) { return; }

    var found = false;
    var names = HashTable<const u8[:], i64> {};
    for &field in fields {
        let name = program.sources[field.name.start..field.name.end];
        let count = get(names, name);
        insert(names, name, if count == null { 1 } else { count + 1 });
    }
    for &field in fields {
        let name = program.sources[field.name.start..field.name.end];
        let count = get(names, name);
        if count == null || count != 1 { continue; }
        let item = jsx_collection_element(checker, source, field.annotation, bindings);
        if item.generic < 0 { continue; }
        field.element_parameter = item.generic;
        found = true;
    }
    if !found { return; }
    var inputs: Span[>..<] = [];
    for ordinal in count {
        let start = program.signature_field_names.len;
        for &field in fields {
            if field.element_parameter == ordinal { program.signature_field_names.push(field.name); }
        }
        inputs.push(Span { start: start, end: program.signature_field_names.len });
    }

    var callbacks: ObjectCallback[>..<] = [];
    if member.parameter_start >= 0 && member.parameter_start < member.parameter_end {
        let prior = program.signature_objects[member.parameter_start];
        callbacks.append(program.object_callbacks[prior.start..prior.end]);
    }
    var specialized = false;
    for &field in fields {
        let name = program.sources[field.name.start..field.name.end];
        let count = get(names, name);
        let arrow = get(program.jsx_collection_queries, name);
        if count == null || count != 1 || arrow == null || !arrow { continue; }
        var fn_view = resolve_type_view(checker, source, field.annotation, bindings);
        let nonnull = nonnull_union_constituent(checker, source, fn_view.syntax);
        if nonnull.start < nonnull.end { fn_view = resolve_type_view(checker, source, type_view_slice(fn_view, nonnull.start, nonnull.end), bindings); }
        let parameters = jsx_collection_callback(program, checker, source, offset, fn_view, bindings, inputs, member.value_origin);
        if parameters.start < 0 { continue; }
        var replaced = false;
        for &callback in callbacks {
            if program.sources[callback.name.start..callback.name.end] == name {
                callback.parameters = parameters;
                replaced = true;
                break;
            }
        }
        if !replaced { callbacks.push(ObjectCallback { name: field.name, parameters: parameters }); }
        specialized = true;
    }
    if specialized {
        let first = program.object_callbacks.len;
        program.object_callbacks.append(callbacks);
        insert(program.jsx_collection_callbacks, member.value_origin, Span { start: first, end: program.object_callbacks.len });
    }
}

struct JsxCallbackMember {
    name: Span,
    ordinal: i32,
    inputs: Span = Span { start: 0, end: 0 },
}

// Preserve which property of an object parameter refers to each type parameter of the alias.
fn publish_jsx_callback_members(program: Program&, checker: Checker&, source: const u8[:], view: TypeView,
                                bindings: TypeViewBinding[>..<]&, parameters: Span, inputs: const Span[:]) -> bool {
    let func = callable_annotation(checker, source, view.syntax.start, view.syntax.end);
    if func.generic_count != 0 || func.parameters.start >= func.parameters.end { return false; }
    var at = first_contextual_parameter(checker, source, func.parameters.start);
    var found = false;
    for slot in parameters.start..parameters.end {
        if at >= func.parameters.end { break; }
        let formal .= checker.type_members[at];
        let value = type_view_slice(view, at + 1, formal.end);
        at = formal.end;
        let shape = program.callback_types[slot].properties;
        if formal.rest || shape.start >= shape.end { continue; }
        var fields: ValuePropertyView[>..<] = [];
        collect_value_property_views(program, checker, source, value, bindings, fields, 12, true);
        let start = program.jsx_callback_members.len;
        for &field in fields {
            let argument = resolve_type_view(checker, source, field.annotation, bindings);
            if argument.generic < 0 { continue; }
            let name = program.sources[field.name.start..field.name.end];
            let property = named_binding_property(program.binding_properties, program.sources, shape, name);
            if property < 0 || program.binding_properties[property].optional { continue; }
            var member = JsxCallbackMember { name: field.name, ordinal: argument.generic };
            if inputs.len > 0 {
                member.inputs = inputs[argument.generic];
                if member.inputs.start >= member.inputs.end { continue; }
            }
            program.jsx_callback_members.push(member);
        }
        if start < program.jsx_callback_members.len {
            insert(program.jsx_callback_member_ranges, slot, Span { start: start, end: program.jsx_callback_members.len });
            found = true;
        }
    }
    return found;
}

fn jsx_collection_callback(program: Program&, checker: Checker&, source: const u8[:], offset: i64, view: TypeView,
                           bindings: TypeViewBinding[>..<]&, inputs: const Span[:], origin: i64) -> Span {
    let absent = Span { start: -1, end: -1 };
    if view.syntax.start >= view.syntax.end { return absent; }
    let func = callable_annotation(checker, source, view.syntax.start, view.syntax.end);
    if func.generic_count != 0 { return absent; }
    if func.parameters.start == func.parameters.end {
        let imported .= imported_named_type(checker, source, view.syntax, true);
        if imported.call_parameters < 0 { return absent; }
        let base = program.call_arguments[imported.call_parameters];
        let templates = program.call_arguments[imported.call_parameters + 1];
        let first = program.callback_types.len;
        var found = false;
        for param in base.start..base.end {
            let slot = first + param - base.start;
            if templates.end > templates.start {
                let formal = program.callback_type_parameters[templates.start + param - base.start];
                let arg = resolve_type_view(checker, source, type_argument_view(checker, view, formal.position), bindings);
                if formal.position >= 0 && arg.generic >= 0 && inputs[arg.generic].start < inputs[arg.generic].end {
                    insert(program.callback_argument_templates, slot, CallbackArgumentTemplate { jsx_inputs: inputs[arg.generic],
                        origin: origin, parameter: CallbackTypeParameter { position: arg.generic, optional: formal.optional } });
                    found = true;
                }
            }
            let fields = get(program.jsx_callback_member_ranges, param);
            if fields == null { continue; }
            let start = program.jsx_callback_members.len;
            for i in fields.start..fields.end {
                var member = program.jsx_callback_members[i];
                let arg = resolve_type_view(checker, source, type_argument_view(checker, view, member.ordinal), bindings);
                if arg.generic < 0 || inputs[arg.generic].start >= inputs[arg.generic].end { continue; }
                member.ordinal = arg.generic;
                member.inputs = inputs[arg.generic];
                program.jsx_callback_members.push(member);
            }
            if start < program.jsx_callback_members.len {
                insert(program.jsx_callback_member_ranges, slot, Span { start: start, end: program.jsx_callback_members.len });
                found = true;
            }
        }
        if !found { return absent; }
        for i in base.start..base.end { let parameter = program.callback_types[i]; program.callback_types.push(parameter); }
        return Span { start: first, end: program.callback_types.len };
    }
    var i = func.parameters.start;
    var uses_input = false;
    var object_parameter = false;
    while i < func.parameters.end {
        let formal .= checker.type_members[i];
        let value = resolve_type_view(checker, source, type_view_slice(view, i + 1, formal.end), bindings);
        var generic = value.generic;
        if generic < 0 && value.syntax.start < value.syntax.end {
            generic = jsx_collection_element(checker, source, value, bindings).generic;
            let node .= checker.type_members[value.syntax.start];
            object_parameter = object_parameter || node.kind == TypeSyntaxKind.Object || node.arguments > 0;
        }
        if generic >= 0 && inputs[generic].start < inputs[generic].end { uses_input = true; }
        i = formal.end;
    }
    if !uses_input && !object_parameter { return absent; }
    let parameters = publish_bound_callback(program, checker, source, offset, view, bindings, origin);
    if parameters.start < 0 { return absent; }
    if object_parameter && publish_jsx_callback_members(program, checker, source, view, bindings, parameters, inputs) { uses_input = true; }
    if !uses_input { return absent; }
    for slot in parameters.start..parameters.end {
        let template = get(program.callback_argument_templates, slot);
        if template != null { template.jsx_inputs = inputs[template.parameter.position]; }
    }
    return parameters;
}

fn jsx_signature_callbacks(checker: Checker&, member: const ModuleExport&) -> Span {
    let callbacks = get(checker.jsx_collection_callbacks, member.value_origin);
    if callbacks != null && callbacks.end <= checker.published_objects.len { return callbacks; }
    if member.parameter_start >= 0 && member.parameter_start < member.parameter_end {
        return checker.published_signature_objects[member.parameter_start];
    }
    return member.jsx_props.callbacks;
}

fn jsx_collection_input(checker: Checker&, source: const u8[:], jsx: Expression, inputs: Span) -> i64 {
    let expressions = checker.expressions;
    var receiver = -1;
    var part = expressions[jsx.left].right;
    while part >= 0 {
        let attr .= expressions[part];
        part = attr.right;
        if jsx.body >= 0 && attr.token.end >= jsx.body { break; }
        if attr.alternate < 0 {
            if attr.left >= 0 { receiver = -1; }
            continue;
        }
        let name = source[attr.alternate..jsx_name_end(source, attr.alternate)];
        for field in checker.published_signature_field_names[inputs.start..inputs.end] {
            if checker.published_sources[field.start..field.end] == name {
                // Two independently supplied collections can infer different element types.
                if receiver >= 0 { return -1; }
                receiver = attr.left;
                break;
            }
        }
    }
    return receiver;
}

struct JsxMemberAnnotation {
    slot: i64,
    name: Span,
    annotation: Span,
    rows: i64 = -1,
    properties: Span = Span { start: 0, end: 0 },
    types: u8 = TYPE_UNKNOWN,
}

// Resolve either a destructured binding or a property read on the callback argument.
fn jsx_member_index(checker: Checker&, source: const u8[:], expressions: const Expression[:], owner: i64, index: i64) -> i64 {
    let access .= expressions[index];
    let property = access.kind == ExpressionKind.Property || access.kind == ExpressionKind.Element;
    let target = if property { ungroup(expressions, access.left) } else { index };
    let leaf .= expressions[target];
    if leaf.kind != ExpressionKind.Leaf || leaf.token.kind != TokenKind.Identifier || local_reference(checker, target) >= 0 { return -1; }
    let name = source[leaf.token.start..leaf.token.end];
    let arrow = arrow_parameter(checker, source, expressions, owner, name);
    if arrow < 0 { return -1; }
    let formal .= expressions[arrow];
    if formal.kind != ExpressionKind.ArrowParameter || formal.left != formal.alternate || formal.rest { return -1; }
    var key = leaf.token;
    if property {
        if formal.binding >= 0 { return -1; }
        key = member_key(expressions, index);
        if key.kind == TokenKind.End { return -1; }
    } else {
        let member = direct_object_binding_member(source, expressions, formal.binding, name);
        if member < 0 { return -1; }
        key = expressions[member].token;
    }
    let slot = callback_parameter_slot(checker, expressions, arrow);
    let text = object_member_name(source, key);
    for &field, i in checker.jsx_annotation_fields[..checker.jsx_annotation_count] {
        if field.slot == slot && checker.published_sources[field.name.start..field.name.end] == text { return i; }
    }
    return -1;
}

fn jsx_element_argument(checker: Checker&, source: const u8[:], owner: i64, jsx: Expression, ordinal: i32, inputs: Span) -> Span, i64 {
    let empty = Span { start: 0, end: 0 };
    if jsx.type_start < jsx.type_end {
        var argument = jsx.type_start;
        for position in ordinal {
            if argument >= jsx.type_end { break; }
            argument = checker.type_members[argument].argument_end;
        }
        if argument < jsx.type_end { return Span { start: argument, end: checker.type_members[argument].argument_end }, -1; }
    } else {
        let receiver = jsx_collection_input(checker, source, jsx, inputs);
        if receiver >= 0 { return array_callback_element_annotation(checker, source, checker.declarations, checker.expressions, owner, receiver), receiver; }
    }
    return empty, -1;
}

fn materialize_jsx_callback(checker: Checker&, source: const u8[:], owner: i64, jsx: Expression, signature: Span) -> Span {
    let context = materialize_callback_context(checker, signature);
    if context.start < 0 || checker.jsx_collection_callbacks.count == 0 { return context; }
    let expressions = checker.expressions;
    for i in signature.start..signature.end {
        let slot = context.start + i - signature.start;
        let range = get(checker.jsx_callback_member_ranges, i);
        let fields = if range == null { Span { start: 0, end: 0 } } else { range as Span };
        if fields.start < fields.end && fields.end <= checker.jsx_callback_members.len {
            for member in checker.jsx_callback_members[fields.start..fields.end] {
                if member.inputs.start >= member.inputs.end || member.inputs.end > checker.published_signature_field_names.len { continue; }
                let annotation, receiver = jsx_element_argument(checker, source, owner, jsx, member.ordinal, member.inputs);
                var field = JsxMemberAnnotation { slot: slot, name: member.name, annotation: annotation };
                if annotation.start < annotation.end {
                    field.types = resolve_annotation(checker, source, checker.declarations, checker.type_members, annotation.start, annotation.end);
                } else {
                    if receiver < 0 { continue; }
                    let known, types = array_callback_receiver(checker, source, checker.declarations, expressions, owner, receiver);
                    if !known { continue; }
                    field.types = types;
                    let literal, _, _ = const_literal_source(checker, source, expressions, owner, receiver);
                    if expressions[literal].kind == ExpressionKind.Array { field.rows = literal; }
                    else {
                        let shape = imported_array_element_properties(checker, source, checker.declarations, expressions, owner, receiver, jsx.token.start);
                        field.properties = shape.fields;
                    }
                }
                if checker.jsx_annotation_count == checker.jsx_annotation_fields.len { checker.jsx_annotation_fields.push(field); }
                else { checker.jsx_annotation_fields[checker.jsx_annotation_count] = field; }
                checker.jsx_annotation_count += 1;
            }
        }
        let template = get(checker.callback_argument_templates, i);
        if template == null || template.jsx_inputs.start >= template.jsx_inputs.end ||
           template.jsx_inputs.end > checker.published_signature_field_names.len { continue; }
        let annotation, receiver = jsx_element_argument(checker, source, owner, jsx, template.parameter.position, template.jsx_inputs);
        if receiver >= 0 && annotation.start == annotation.end {
            let literal, _, _ = const_literal_source(checker, source, expressions, owner, receiver);
            if expressions[literal].kind == ExpressionKind.Array { insert(checker.callback_literal_rows, slot, literal); }
            let known, types = array_callback_receiver(checker, source, checker.declarations, expressions, owner, receiver);
            if known {
                let shape = imported_array_element_properties(checker, source, checker.declarations, expressions, owner, receiver, jsx.token.start);
                checker.imported_context_types[slot].properties = shape.fields;
                checker.imported_context_types[slot].types = if template.parameter.optional && types != TYPE_UNKNOWN { types | TYPE_UNDEFINED } else { types };
            }
        }
        if annotation.start < annotation.end {
            set_callback_annotation(checker, source, annotation, checker.imported_context_types[slot], template.parameter.optional);
            if !template.parameter.optional { insert(checker.callback_type_arguments, slot, annotation); }
        }
    }
    return context;
}

// Resolve the first constructor parameter in its declaring file, then substitute
// each extends argument on the way back to the component's own type parameters.
fn class_props_annotation(program: Program&, chain: const i64[:], heritage_file: i64, constructor: i64) -> i64, Span {
    let empty = Span { start: 0, end: 0 };
    let file .= program.parsed[heritage_file];
    let method .= program.declarations[constructor];
    if method.parameter_start >= method.parameter_end { return -1, empty; }
    let first .= program.parameters[file.parameters.start + method.parameter_start];
    if first.rest { return -1, empty; }
    var annotation = Span { start: first.type_start, end: first.type_end };
    var depth = chain.len - 1;
    while depth > 0 {
        let class .= program.declarations[chain[depth]];
        let heritage = get(program.class_heritage, chain[depth]);
        if heritage == null { return -1, empty; }
        let parsed .= program.parsed[heritage.file];
        let nodes = program.members[parsed.members.start..parsed.members.end];
        let source = program.sources[parsed.source.start..parsed.source.end];
        let ordinal = type_parameter_index(source, nodes, Span { start: class.generic_start, end: class.generic_end }, annotation);
        if ordinal < 0 { break; }
        depth -= 1;
        let derived .= program.declarations[chain[depth]];
        let parent = get(program.class_heritage, chain[depth]);
        if parent == null || derived.initializer < 0 { return -1, empty; }
        let child .= program.parsed[parent.file];
        let base .= program.expressions[child.expressions.start + derived.initializer];
        let types = program.members[child.members.start..child.members.end];
        var argument = base.type_start;
        for previous in ordinal {
            if argument >= base.type_end || types[argument].argument_end <= argument { return -1, empty; }
            argument = types[argument].argument_end;
        }
        if argument >= base.type_end || types[argument].argument_end <= argument || types[argument].argument_end > base.type_end { return -1, empty; }
        annotation = Span { start: argument, end: types[argument].argument_end };
    }
    return depth, annotation;
}

fn publish_jsx_class_collection(program: Program&, checker: Checker&, source: const u8[:], file: i64,
                                member: const ModuleExport&) {
    let origin = member.value_origin;
    let root .= program.declarations[origin];
    if root.generic_count == 0 || program.jsx_collection_queries.count == 0 { return; }
    var chain: i64[>..<] = [];
    var current = origin;
    var props = Span { start: 0, end: 0 };
    var depth = -1;
    while current >= 0 {
        for active in chain { if active == current { return; } }
        let heritage = get(program.class_heritage, current);
        if heritage == null { return; }
        chain.push(current);
        let owner .= program.declarations[current];
        let parsed .= program.parsed[heritage.file];
        let text = program.sources[parsed.source.start..parsed.source.end];
        for index in current + 1..current + 1 + owner.class_member_count {
            let method .= program.declarations[index];
            if !method.function_declaration || method.static_member || method.accessor != 0 ||
               !spells(text, method.name, "constructor") { continue; }
            let position, annotation = class_props_annotation(program, chain, heritage.file, index);
            if position < 0 || annotation.start >= annotation.end ||
               (depth >= 0 && (depth != position || props != annotation)) { return; }
            depth = position;
            props = annotation;
        }
        if depth >= 0 { break; }
        current = heritage.base;
    }
    if depth < 0 { return; }
    var bindings: TypeViewBinding[>..<] = [];
    var view = generic_parameter_view(checker, origin - checker.declaration_base, props, root.generic_start, root.generic_count, bindings);
    for level in depth {
        let next = chain[level + 1];
        let parent = get(program.class_heritage, next);
        if parent == null || parent.file != file { return; }
        let decl .= program.declarations[next];
        let child .= program.declarations[chain[level]];
        let base .= checker.expressions[child.initializer];
        var parameter = decl.generic_start;
        var argument = base.type_start;
        let start = bindings.len;
        for ordinal in decl.generic_count {
            let formal .= checker.type_members[parameter];
            let actual = if argument < base.type_end {
                type_view_slice(view, argument, checker.type_members[argument].argument_end)
            } else {
                TypeView { syntax: Span { start: formal.base_end, end: formal.end }, bindings: Span { start: start, end: bindings.len },
                           owner: next - checker.declaration_base }
            };
            if argument < base.type_end { argument = actual.syntax.end; }
            bindings.push(TypeViewBinding { name: formal.token, value: actual });
            parameter = formal.end;
        }
        view.owner = next - checker.declaration_base;
        view.bindings = Span { start: start, end: bindings.len };
    }
    publish_jsx_collection_view(program, checker, source, file, member, view, bindings, root.generic_count);
}
