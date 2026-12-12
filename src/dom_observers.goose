enum ObserverKind { None, Intersection, Resize, Mutation }

struct ObserverValue {
    kind: ObserverKind = ObserverKind.None,
    entries: bool = false,
    controller: bool = false,
}

fn observer_constructor(checker: Checker&, source: const u8[:], owner: i64, callee: i64) -> ObserverKind {
    let token = checker.expressions[callee].token;
    let name = source[token.start..token.end];
    let kind = if name == "IntersectionObserver" { ObserverKind.Intersection }
               else if name == "ResizeObserver" { ObserverKind.Resize }
               else if name == "MutationObserver" { ObserverKind.Mutation }
               else { ObserverKind.None };
    if kind == ObserverKind.None || !standard_static_receiver(checker, source, checker.declarations,
                                                              checker.expressions, owner, callee, name) {
        return ObserverKind.None;
    }
    return kind;
}

fn observer_value(checker: Checker&, source: const u8[:], owner: i64, index: i64) -> ObserverValue {
    let expressions = checker.expressions;
    var root = ungroup(expressions, index);
    if expressions[root].kind == ExpressionKind.NonNullAssertion { root = ungroup(expressions, expressions[root].left); }
    let indexed = expressions[root].kind == ExpressionKind.Element;
    if indexed { root = ungroup(expressions, expressions[root].left); }
    let leaf .= expressions[root];
    if leaf.kind != ExpressionKind.Leaf || leaf.token.kind != TokenKind.Identifier { return ObserverValue {}; }
    let name = source[leaf.token.start..leaf.token.end];
    let parameter = arrow_parameter(checker, source, expressions, owner, name);
    if parameter < 0 { return ObserverValue {}; }
    let formal .= expressions[parameter];
    if formal.kind != ExpressionKind.ArrowParameter || formal.rest || formal.left != formal.alternate { return ObserverValue {}; }
    for &scope in checker.arrow_scopes {
        let context .= scope.array_context;
        let first = scope.first_parameter;
        if first < 0 { continue; }
        let second = expressions[first].right;
        if context.observer != ObserverKind.None {
            if parameter == first {
                if formal.binding < 0 { return ObserverValue { kind: context.observer, entries: !indexed }; }
                if !indexed && entry_binding_position(source, expressions, formal.binding, name, expressions.len) >= 0 {
                    return ObserverValue { kind: context.observer };
                }
            }
            if parameter == second && !indexed && formal.binding < 0 {
                return ObserverValue { kind: context.observer, controller: true };
            }
        }
        if context.observer_element != ObserverKind.None && !indexed && formal.binding < 0 &&
           ((parameter == first && context.parameters != 4) ||
            (parameter == second && (context.parameters == 4 || context.compare_elements))) {
            return ObserverValue { kind: context.observer_element };
        }
    }
    return ObserverValue {};
}

fn observer_property(checker: Checker&, source: const u8[:], path: const u8[:], owner: i64,
                     access: const Expression&, report: bool) -> u8 {
    let key = source[access.token.start..access.token.end];
    let receiver .= checker.expressions[ungroup(checker.expressions, access.left)];
    if receiver.kind == ExpressionKind.Property {
        let outer = observer_value(checker, source, owner, receiver.left);
        if outer.entries || outer.controller || outer.kind == ObserverKind.None { return TYPE_UNKNOWN; }
        let field = source[receiver.token.start..receiver.token.end];
        if key == "length" && ((outer.kind == ObserverKind.Resize &&
            (field == "contentBoxSize" || field == "borderBoxSize" || field == "devicePixelContentBoxSize")) ||
            (outer.kind == ObserverKind.Mutation && (field == "addedNodes" || field == "removedNodes"))) { return TYPE_NUMBER; }
        if ((outer.kind == ObserverKind.Resize && field == "contentRect") ||
            (outer.kind == ObserverKind.Intersection && (field == "boundingClientRect" || field == "intersectionRect"))) &&
           contains_sorted_name("bottom height left right top width x y", key) { return TYPE_NUMBER; }
        return TYPE_UNKNOWN;
    }
    let value = observer_value(checker, source, owner, access.left);
    if value.kind == ObserverKind.None { return TYPE_UNKNOWN; }
    if value.entries { return if key == "length" { TYPE_NUMBER } else { TYPE_UNKNOWN }; }
    if object_prototype_property(key) { return TYPE_UNKNOWN; }
    var members = "";
    var display = "";
    if value.controller {
        if value.kind == ObserverKind.Intersection {
            if key == "rootMargin" || key == "scrollMargin" { return TYPE_STRING; }
            display = "IntersectionObserver";
            members = "disconnect observe root rootMargin scrollMargin takeRecords thresholds unobserve";
        } else if value.kind == ObserverKind.Resize {
            display = "ResizeObserver";
            members = "disconnect observe unobserve";
        } else {
            display = "MutationObserver";
            members = "disconnect observe takeRecords";
        }
    } else if value.kind == ObserverKind.Intersection {
        if key == "intersectionRatio" || key == "time" { return TYPE_NUMBER; }
        if key == "isIntersecting" { return TYPE_BOOLEAN; }
        display = "IntersectionObserverEntry";
        members = "boundingClientRect intersectionRatio intersectionRect isIntersecting rootBounds target time";
    } else if value.kind == ObserverKind.Resize {
        display = "ResizeObserverEntry";
        members = "borderBoxSize contentBoxSize contentRect devicePixelContentBoxSize target";
    } else {
        if key == "type" { return TYPE_STRING; }
        if key == "attributeName" || key == "attributeNamespace" || key == "oldValue" {
            return if checker.strict_null_checks { TYPE_STRING | TYPE_NULL } else { TYPE_STRING };
        }
        display = "MutationRecord";
        members = "addedNodes attributeName attributeNamespace nextSibling oldValue previousSibling removedNodes target type";
    }
    if report && !contains_sorted_name(members, key) {
        seek_diagnostic(checker, source, access.token.start);
        report_missing_property(checker.diagnostics, path, checker.position, key, display, primitive_suggestion(key, members));
        checker.failed = true;
    }
    return TYPE_UNKNOWN;
}
