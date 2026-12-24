package ast

// ReserveIds makes the ids that this process gives from now on differ from those of other processes that share its nodes.
func ReserveIds(process int) {
	nextNodeId.Store(uint64(process) << 32)
	nextSymbolId.Store(uint64(process) << 32)
}
