package ast

// statementNames has the statements of the blocks that were searched last by the names that they declare. Statements do not
// change after parsing.
var statementNames = make(map[*Node]map[string][]*Node)

// statementsNamed returns the statements of a block for which NodeHasName is true, in order.
func statementsNamed(block, name *Node) []*Node {
	if statements := block.Statements(); len(statements) <= 8 {
		var result []*Node
		for _, statement := range statements {
			if NodeHasName(statement, name) {
				result = append(result, statement)
			}
		}
		return result
	}
	names := statementNames[block]
	if names == nil {
		if len(statementNames) == 16 {
			clear(statementNames)
		}
		names = make(map[string][]*Node)
		statementNames[block] = names
		for _, statement := range block.Statements() {
			add := func(node *Node) {
				if IsIdentifier(node) {
					named := names[node.Text()]
					if len(named) == 0 || named[len(named)-1] != statement {
						names[node.Text()] = append(named, statement)
					}
				}
			}
			if name := statement.Name(); name != nil {
				add(name)
			} else if IsVariableStatement(statement) {
				for _, declaration := range statement.AsVariableStatement().DeclarationList.AsVariableDeclarationList().Declarations.Nodes {
					if name := declaration.Name(); name != nil {
						add(name)
					}
				}
			}
		}
	}
	return names[name.Text()]
}
