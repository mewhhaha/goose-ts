enum EffectDirectiveScope { Section, NextLine, File }

struct EffectDirective {
    offset: i64,
    line: i64,
    rule: EffectRule,
    severity: EffectSeverity,
    scope: EffectDirectiveScope,
    used: bool = false,
}

fn effect_directive_rule(name: const u8[:]) -> EffectRule {
    if name == "*" { return EffectRule.All; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.Unstable)) { return EffectRule.Unstable; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.SucceedVoid)) { return EffectRule.SucceedVoid; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.SucceedOption)) { return EffectRule.SucceedOption; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.MapSome)) { return EffectRule.MapSome; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.CatchSucceed)) { return EffectRule.CatchSucceed; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.SingleYield)) { return EffectRule.SingleYield; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.PipeChain)) { return EffectRule.PipeChain; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.TryCatch)) { return EffectRule.TryCatch; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.AbortController)) { return EffectRule.AbortController; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.NestedRun)) { return EffectRule.NestedRun; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.FlatmapCondition)) { return EffectRule.FlatmapCondition; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.FlatmapSequence)) { return EffectRule.FlatmapSequence; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.ConditionalRefail)) { return EffectRule.ConditionalRefail; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.ReturnInGen)) { return EffectRule.ReturnInGen; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.UnnecessaryFail)) { return EffectRule.UnnecessaryFail; }
    if ascii_equal_folded(name, effect_rule_name(EffectRule.UnusedDirective)) { return EffectRule.UnusedDirective; }
    return EffectRule.Unknown;
}

let EFFECT_WORD = byte_set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_");
let EFFECT_DIRECTIVE_SPACE = byte_set([9 as u8, 12 as u8, 13 as u8, 32 as u8]);

fn collect_effect_directives(source: const u8[:], directives: EffectDirective[>..]&) {
    var position = DiagnosticPosition { offset: 0, line: 1, column: 1 };
    var at = 0;
    while at < source.len {
        let found = find_any(source[at..], TS_DIRECTIVE_START);
        if found < 0 { return; }
        let offset = at + found;
        at = offset + 1;
        if !starts_with(source[offset..], "@effect-diagnostics") { continue; }
        at = offset + 19;
        let next = starts_with(source[at..], "-next-line");
        if next { at += 10; }
        if at >= source.len || !EFFECT_DIRECTIVE_SPACE.members[source[at]] { continue; }
        advance_position(position, source, offset);
        let first = directives.len;
        var skip_file = false;
        while at < source.len {
            let byte = source[at];
            if EFFECT_DIRECTIVE_SPACE.members[byte] || byte == '-' || byte == ':' { at += 1; continue; }
            if !EFFECT_WORD.members[byte] && byte != '*' { break; }
            let start = at;
            at += 1;
            if byte != '*' {
                while at < source.len && EFFECT_WORD.members[source[at]] { at += 1; }
            }
            if at + 1 >= source.len || source[at] != ':' || !EFFECT_WORD.members[source[at + 1]] { continue; }
            let name = source[start..at];
            at += 1;
            let setting = at;
            while at < source.len && EFFECT_WORD.members[source[at]] { at += 1; }
            if at + 1 < source.len && source[at] == '-' && EFFECT_WORD.members[source[at + 1]] {
                at += 1;
                while at < source.len && EFFECT_WORD.members[source[at]] { at += 1; }
            }
            let value = source[setting..at];
            let file = ascii_equal_folded(value, "skip-file");
            skip_file = skip_file || file;
            directives.push(EffectDirective {
                offset: offset, line: position.line, rule: effect_directive_rule(name), severity: effect_severity_setting(value),
                scope: if file { EffectDirectiveScope.File } else if next { EffectDirectiveScope.NextLine } else { EffectDirectiveScope.Section },
            });
        }
        if skip_file && !next {
            var write = first;
            for index in first..directives.len {
                if directives[index].scope == EffectDirectiveScope.File {
                    directives[write] = directives[index];
                    write += 1;
                }
            }
            while directives.len > write { directives.pop(); }
        }
        at = next_line_break(source, at);
    }
}

fn directive_rule_enabled(directives: const EffectDirective[:], rule: EffectRule) -> bool {
    for &directive in directives {
        if (directive.rule == rule || directive.rule == EffectRule.All) && directive.severity != EffectSeverity.Off { return true; }
    }
    return false;
}

fn enable_directed_rule(option: EffectRuleOptions&, directives: const EffectDirective[:]) {
    if option.severity == EffectSeverity.Off && directive_rule_enabled(directives, option.rule) {
        option.severity = EffectSeverity.Error;
    }
}

fn enable_directed_rules(options: EffectOptions&, directives: const EffectDirective[:]) {
    enable_directed_rule(options.unstable, directives);
    enable_directed_rule(options.succeed_void, directives);
    enable_directed_rule(options.succeed_option, directives);
    enable_directed_rule(options.map_some, directives);
    enable_directed_rule(options.catch_succeed, directives);
    enable_directed_rule(options.single_yield, directives);
    enable_directed_rule(options.pipe_chain, directives);
    enable_directed_rule(options.try_catch, directives);
    enable_directed_rule(options.abort_controller, directives);
    enable_directed_rule(options.nested_run, directives);
    enable_directed_rule(options.flatmap_condition, directives);
    enable_directed_rule(options.flatmap_sequence, directives);
    enable_directed_rule(options.conditional_refail, directives);
    enable_directed_rule(options.return_in_gen, directives);
    enable_directed_rule(options.unnecessary_fail, directives);
}

fn effective_site_rule(directives: EffectDirective[:], base: EffectRuleOptions, output: EffectOutputOptions, line: i64) -> EffectRuleOptions {
    var selected = -1;
    for &directive, index in directives {
        if directive.rule != base.rule && directive.rule != EffectRule.All { continue; }
        if directive.scope == EffectDirectiveScope.File { return EffectRuleOptions {}; }
        if directive.scope == EffectDirectiveScope.NextLine {
            if directive.line + 1 == line && (selected < 0 || directives[selected].scope != EffectDirectiveScope.NextLine) { selected = index; }
        } else if directive.line <= line && (selected < 0 || (directives[selected].scope == EffectDirectiveScope.Section &&
                   directive.line > directives[selected].line)) { selected = index; }
    }
    if selected < 0 { return base; }
    directives[selected].used = true;
    return effect_output_rule(base.rule, directives[selected].severity, output);
}

fn report_unused_effect_directives(checker: Checker&, source: const u8[:], path: const u8[:],
                                  directives: const EffectDirective[:], rule: EffectRuleOptions) {
    if rule.severity == EffectSeverity.Off { return; }
    for &directive in directives {
        if directive.scope == EffectDirectiveScope.File && directive.rule == EffectRule.All { return; }
    }
    var first = 0;
    while first < directives.len {
        let directive .= directives[first];
        var end = first;
        var unused = directive.scope == EffectDirectiveScope.NextLine;
        while end < directives.len && directives[end].offset == directive.offset {
            let item .= directives[end];
            // A rule outside this checker's coverage may have consumed the directive.
            unused = unused && !item.used && item.rule != EffectRule.All && item.rule != EffectRule.Unknown;
            end += 1;
        }
        if unused {
            seek_diagnostic(checker, source, directive.offset);
            append_diagnostic_position(checker.diagnostics, path, checker.position, true,
                                       effect_severity_name(rule.severity), true, rule.affects_exit);
            checker.diagnostics.text.append("TS377000: @effect-diagnostics directive has no effect.\n");
            checker.failed = true;
        }
        first = end;
    }
}
