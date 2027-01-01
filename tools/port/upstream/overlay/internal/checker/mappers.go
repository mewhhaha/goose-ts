package checker

// Upstream combines type mappers by making one that refers to both, so a mapper for a few type parameters can be a tree of
// them. Here a mapper for up to four type parameters is one object without references: PairTypeMapper and the like. But
// upstream sorts types by the mappers that made them, and with that the members of a union, so tree keeps the shape.
//
// Its low byte is the number of a shape among those with as many type parameters, see mapperTree.split. The first two
// are leaves: what newTypeMapper makes, and a composite one, which upstream does not look into. Above it are two bits for
// each of the first three type parameters: whether a later part of the tree maps what the first part gives for it. Then
// the object has only the last result, and upstream compares the first one, which is the source that many places further.
const (
	treeList     = 0
	treeOpaque   = 1
	treeMerged   = 2
	treesOfOne   = 2
	treesOfTwo   = treeMerged + treesOfOne*treesOfOne
	treesOfThree = treeMerged + 2*treesOfOne*treesOfTwo
	treeBits     = 8
)

func (m *TypeMapper) withTree(tree uint16) *TypeMapper {
	m.tree = tree
	return m
}

// prependEntry returns the mapper that maps s to t, and then everything as m does. It returns nil if that needs a tree.
// The tree is that of the part for s.
func prependEntry(s *Type, t *Type, tree uint16, m *TypeMapper) *TypeMapper {
	var later uint16
	shape, moved := m.tree&(1<<treeBits-1), m.tree>>treeBits<<(treeBits+2)
	switch m.kind {
	case TypeMapperKindSimple:
		d := castTypeMapper[SimpleTypeMapper](m, TypeMapperKindSimple)
		if t == d.source {
			t, later = d.target, 1
		}
		return newPairTypeMapper(s, d.source, t, d.target).withTree(treeMerged + tree*treesOfOne + shape | later<<treeBits)
	case TypeMapperKindPair:
		p := castTypeMapper[PairTypeMapper](m, TypeMapperKindPair)
		if t == p.s0 {
			t, later = p.t0, 1
		} else if t == p.s1 {
			t, later = p.t1, 2
		}
		return newTripleTypeMapper(s, p.s0, p.s1, t, p.t0, p.t1).withTree(treeMerged + tree*treesOfTwo + shape | later<<treeBits | moved)
	case TypeMapperKindTriple:
		tr := castTypeMapper[TripleTypeMapper](m, TypeMapperKindTriple)
		if t == tr.s0 {
			t, later = tr.t0, 1
		} else if t == tr.s1 {
			t, later = tr.t1, 2
		} else if t == tr.s2 {
			t, later = tr.t2, 3
		}
		return newQuadTypeMapper(s, tr.s0, tr.s1, tr.s2, t, tr.t0, tr.t1, tr.t2).withTree(treeMerged + tree*treesOfThree + shape | later<<treeBits | moved)
	}
	return nil
}

// appendEntry returns the mapper that maps everything as m does, and then s to t. It returns nil if that needs a tree.
func appendEntry(m *TypeMapper, s *Type, t *Type, tree uint16) *TypeMapper {
	shape, later := m.tree&(1<<treeBits-1), m.tree>>treeBits
	switch m.kind {
	case TypeMapperKindSimple:
		d := castTypeMapper[SimpleTypeMapper](m, TypeMapperKindSimple)
		t0 := d.target
		if t0 == s {
			t0, later = t, 1
		}
		return newPairTypeMapper(d.source, s, t0, t).withTree(treeMerged + shape*treesOfOne + tree | later<<treeBits)
	case TypeMapperKindPair:
		p := castTypeMapper[PairTypeMapper](m, TypeMapperKindPair)
		t0, t1 := p.t0, p.t1
		if t0 == s {
			t0, later = t, movedBy(later, 0, 2)
		}
		if t1 == s {
			t1, later = t, movedBy(later, 1, 1)
		}
		return newTripleTypeMapper(p.s0, p.s1, s, t0, t1, t).withTree(treeMerged + treesOfOne*treesOfTwo + shape*treesOfOne + tree | later<<treeBits)
	case TypeMapperKindTriple:
		tr := castTypeMapper[TripleTypeMapper](m, TypeMapperKindTriple)
		t0, t1, t2 := tr.t0, tr.t1, tr.t2
		if t0 == s {
			t0, later = t, movedBy(later, 0, 3)
		}
		if t1 == s {
			t1, later = t, movedBy(later, 1, 2)
		}
		if t2 == s {
			t2, later = t, movedBy(later, 2, 1)
		}
		return newQuadTypeMapper(tr.s0, tr.s1, tr.s2, s, t0, t1, t2, t).
			withTree(treeMerged + treesOfOne*treesOfThree + treesOfTwo*treesOfTwo + shape*treesOfOne + tree | later<<treeBits)
	}
	return nil
}

// mergePairs returns the mapper that maps as m1 and then as m2 does.
func mergePairs(m1 *TypeMapper, m2 *TypeMapper) *TypeMapper {
	p1, p2 := castTypeMapper[PairTypeMapper](m1, TypeMapperKindPair), castTypeMapper[PairTypeMapper](m2, TypeMapperKindPair)
	later := m1.tree>>treeBits | m2.tree>>treeBits<<4
	t0, t1 := p1.t0, p1.t1
	if t0 == p2.s0 {
		t0, later = p2.t0, movedBy(later, 0, 2)
	} else if t0 == p2.s1 {
		t0, later = p2.t1, movedBy(later, 0, 3)
	}
	if t1 == p2.s0 {
		t1, later = p2.t0, movedBy(later, 1, 1)
	} else if t1 == p2.s1 {
		t1, later = p2.t1, movedBy(later, 1, 2)
	}
	const mask = 1<<treeBits - 1
	return newQuadTypeMapper(p1.s0, p1.s1, p2.s0, p2.s1, t0, t1, p2.t0, p2.t1).
		withTree(treeMerged + treesOfOne*treesOfThree + (m1.tree&mask)*treesOfTwo + m2.tree&mask | later<<treeBits)
}

// movedBy notes that the result for the type parameter at a place is that of the one some places further, unless it
// already was that of another one.
func movedBy(later uint16, place uint16, places uint16) uint16 {
	if later>>(place*2)&3 != 0 {
		return later
	}
	return later | places<<(place*2)
}

// opaqueMapper returns a mapper that does the same as m, which upstream would not look into when it sorts types. It returns
// nil if m is no small mapper.
func opaqueMapper(m *TypeMapper) *TypeMapper {
	if comparableMapperKind(m.kind) == TypeMapperKindUnknown && m.count() == 0 || m.count() != 0 && m.tree == treeOpaque {
		return m
	}
	switch m.kind {
	case TypeMapperKindSimple:
		d := castTypeMapper[SimpleTypeMapper](m, TypeMapperKindSimple)
		return newSimpleTypeMapper(d.source, d.target).withTree(treeOpaque)
	case TypeMapperKindPair:
		p := castTypeMapper[PairTypeMapper](m, TypeMapperKindPair)
		return newPairTypeMapper(p.s0, p.s1, p.t0, p.t1).withTree(treeOpaque)
	case TypeMapperKindTriple:
		tr := castTypeMapper[TripleTypeMapper](m, TypeMapperKindTriple)
		return newTripleTypeMapper(tr.s0, tr.s1, tr.s2, tr.t0, tr.t1, tr.t2).withTree(treeOpaque)
	case TypeMapperKindQuad:
		q := castTypeMapper[QuadTypeMapper](m, TypeMapperKindQuad)
		return newQuadTypeMapper(q.s0, q.s1, q.s2, q.s3, q.t0, q.t1, q.t2, q.t3).withTree(treeOpaque)
	}
	return nil
}

// count returns for how many type parameters a small mapper is, or 0 for another one.
func (m *TypeMapper) count() int {
	switch m.kind {
	case TypeMapperKindSimple:
		return 1
	case TypeMapperKindPair:
		return 2
	case TypeMapperKindTriple:
		return 3
	case TypeMapperKindQuad:
		return 4
	}
	return 0
}

// entry returns the type parameter at a place of a small mapper, and the type for it.
func (m *TypeMapper) entry(place int) (*Type, *Type) {
	switch m.kind {
	case TypeMapperKindSimple:
		d := castTypeMapper[SimpleTypeMapper](m, TypeMapperKindSimple)
		return d.source, d.target
	case TypeMapperKindPair:
		p := castTypeMapper[PairTypeMapper](m, TypeMapperKindPair)
		if place == 0 {
			return p.s0, p.t0
		}
		return p.s1, p.t1
	case TypeMapperKindTriple:
		tr := castTypeMapper[TripleTypeMapper](m, TypeMapperKindTriple)
		switch place {
		case 0:
			return tr.s0, tr.t0
		case 1:
			return tr.s1, tr.t1
		}
		return tr.s2, tr.t2
	}
	q := castTypeMapper[QuadTypeMapper](m, TypeMapperKindQuad)
	switch place {
	case 0:
		return q.s0, q.t0
	case 1:
		return q.s1, q.t1
	case 2:
		return q.s2, q.t2
	}
	return q.s3, q.t3
}

// mapperTree stands for one of upstream's mappers: a mapper here, or a part of a small one.
type mapperTree struct {
	m     *TypeMapper
	shape int
	first int
	count int // 0 for the whole of a mapper that is not a small one
}

func treeOfMapper(m *TypeMapper) mapperTree {
	if m == nil {
		return mapperTree{}
	}
	return mapperTree{m: m, shape: int(m.tree & (1<<treeBits - 1)), count: m.count()}
}

func (v mapperTree) kind() TypeMapperKind {
	switch {
	case v.count == 0:
		return comparableMapperKind(v.m.kind)
	case v.shape == treeOpaque:
		return TypeMapperKindUnknown
	case v.shape != treeList:
		return TypeMapperKindMerged
	case v.count == 1:
		return TypeMapperKindSimple
	}
	return TypeMapperKindArray
}

// split returns the two parts of a merged mapper.
func (v mapperTree) split() (mapperTree, mapperTree) {
	if v.count == 0 {
		d := castTypeMapper[MergedTypeMapper](v.m, TypeMapperKindMerged)
		return treeOfMapper(d.m1), treeOfMapper(d.m2)
	}
	// The shapes of a length are numbered by that of the first part, and the length of that.
	shape, size, shapes := v.shape-treeMerged, 1, treesOfOne
	switch v.count {
	case 3:
		shapes = treesOfTwo
		if shape >= treesOfOne*treesOfTwo {
			shape, size, shapes = shape-treesOfOne*treesOfTwo, 2, treesOfOne
		}
	case 4:
		shapes = treesOfThree
		if shape >= treesOfOne*treesOfThree {
			shape, size, shapes = shape-treesOfOne*treesOfThree, 2, treesOfTwo
			if shape >= treesOfTwo*treesOfTwo {
				shape, size, shapes = shape-treesOfTwo*treesOfTwo, 3, treesOfOne
			}
		}
	}
	return mapperTree{m: v.m, shape: shape / shapes, first: v.first, count: size},
		mapperTree{m: v.m, shape: shape % shapes, first: v.first + size, count: v.count - size}
}

// sizes returns how many sources and targets a leaf has.
func (v mapperTree) sizes() (int, int) {
	if v.count == 0 {
		d := castTypeMapper[ArrayTypeMapper](v.m, TypeMapperKindArray)
		return len(d.sources), len(d.targets)
	}
	return v.count, v.count
}

func (v mapperTree) source(i int) *Type {
	if v.count == 0 {
		return castTypeMapper[ArrayTypeMapper](v.m, TypeMapperKindArray).sources[i]
	}
	s, _ := v.m.entry(v.first + i)
	return s
}

func (v mapperTree) target(i int) *Type {
	if v.count == 0 {
		return castTypeMapper[ArrayTypeMapper](v.m, TypeMapperKindArray).targets[i]
	}
	place := v.first + i
	s, t := v.m.entry(place)
	if later := int(v.m.tree>>(treeBits+place*2)) & 3; later != 0 && place < 3 {
		s, _ = v.m.entry(place + later)
		return s
	}
	return t
}

// compareSmallMappers compares two mappers for the same type parameters that are trees of the same shape. It returns false
// if they are not.
func compareSmallMappers(m1 *TypeMapper, m2 *TypeMapper) (int, bool) {
	count := m1.count()
	if count == 0 || count != m2.count() || m1.tree != m2.tree || !isPlainTree(count, m1.tree) {
		return 0, false
	}
	for i := range count {
		s1, _ := m1.entry(i)
		s2, _ := m2.entry(i)
		if s1 != s2 {
			return 0, false
		}
	}
	for i := range count {
		_, t1 := m1.entry(i)
		_, t2 := m2.entry(i)
		if t1 != t2 {
			if c := CompareTypes(t1, t2); c != 0 {
				return c, true
			}
		}
	}
	return 0, true
}

// isPlainTree reports whether all leaves of a tree are lists, and the mapper has all their results.
func isPlainTree(count int, tree uint16) bool {
	shapes, more := uint64(1), uint64(0)
	switch count {
	case 2:
		shapes = 0x5
	case 3:
		shapes = 0x44015
	case 4:
		shapes, more = 0x140000000110055, 0x4040000444000014
	}
	if tree < 64 {
		return shapes>>tree&1 != 0
	}
	return tree < 128 && more>>(tree-64)&1 != 0
}

// compareMapperTrees is upstream's compareTypeMappers.
func compareMapperTrees(a, b mapperTree) int {
	if a.m == b.m && a.first == b.first && a.count == b.count {
		return 0
	}
	if a.m == nil {
		return 1
	}
	if b.m == nil {
		return -1
	}
	kind := a.kind()
	if other := b.kind(); kind != other {
		return int(kind) - int(other)
	}
	switch kind {
	case TypeMapperKindSimple, TypeMapperKindArray:
		sources, targets := 1, 1
		if kind == TypeMapperKindArray {
			sources, targets = a.sizes()
			otherSources, otherTargets := b.sizes()
			if sources != otherSources {
				return sources - otherSources
			}
			if c := compareLeaves(a, b, sources, 0); c != 0 {
				return c
			}
			if targets != otherTargets {
				return targets - otherTargets
			}
			return compareLeaves(a, b, 0, targets)
		}
		return compareLeaves(a, b, sources, targets)
	case TypeMapperKindMerged:
		a1, a2 := a.split()
		b1, b2 := b.split()
		if c := compareMapperTrees(a1, b1); c != 0 {
			return c
		}
		return compareMapperTrees(a2, b2)
	}
	return 0
}

func compareLeaves(a, b mapperTree, sources int, targets int) int {
	for i := range sources {
		if c := CompareTypes(a.source(i), b.source(i)); c != 0 {
			return c
		}
	}
	for i := range targets {
		if c := CompareTypes(a.target(i), b.target(i)); c != 0 {
			return c
		}
	}
	return 0
}
