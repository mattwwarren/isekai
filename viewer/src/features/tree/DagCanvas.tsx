import { Background, Controls, type Edge, type Node, ReactFlow } from '@xyflow/react'
import { useMemo } from 'react'
import { layoutTree } from './layout'
import { SkillNode, type SkillNodeData } from './SkillNode'
import type { TreeState } from './store'

import '@xyflow/react/dist/style.css'

const NODE_TYPES = { skill: SkillNode }

interface DagCanvasProps {
  tree: TreeState
  selectedId: string | null
  onSelect: (skillId: string) => void
}

export function DagCanvas({ tree, selectedId, onSelect }: DagCanvasProps): React.ReactElement {
  const nodes = useMemo<Node<SkillNodeData>[]>(() => {
    const dormant = new Set(tree.dormant)
    return layoutTree(tree).flatMap((placement) => {
      const skill = tree.skills[placement.id]
      if (!skill) {
        return []
      }
      return [
        {
          id: placement.id,
          type: 'skill',
          position: { x: placement.x, y: placement.y },
          data: {
            skill,
            dormant: dormant.has(placement.id),
            selected: placement.id === selectedId,
          },
        },
      ]
    })
  }, [tree, selectedId])

  const edges = useMemo<Edge[]>(
    () =>
      Object.entries(tree.lineage).flatMap(([parent, children]) =>
        children
          // A lineage entry can name a parent this actor no longer holds; an
          // edge to a node that is not on the canvas would render as a stray
          // line from nowhere.
          .filter((child) => tree.skills[parent] && tree.skills[child])
          .map((child) => ({ id: `${parent}->${child}`, source: parent, target: child }))
      ),
    [tree]
  )

  return (
    <div className="h-full w-full" data-testid="dag-canvas">
      <ReactFlow
        nodes={nodes}
        edges={edges}
        nodeTypes={NODE_TYPES}
        onNodeClick={(_event, node) => onSelect(node.id)}
        fitView
        proOptions={{ hideAttribution: true }}
      >
        <Background />
        <Controls />
      </ReactFlow>
    </div>
  )
}
