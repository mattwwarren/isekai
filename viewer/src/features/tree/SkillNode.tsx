import { Handle, Position } from '@xyflow/react'
import type { Skill } from '@/api/types'

export interface SkillNodeData extends Record<string, unknown> {
  skill: Skill
  dormant: boolean
  selected: boolean
}

/**
 * One skill: its name, its flavor, and how far along it is.
 *
 * The proficiency bar is capped at 100 for display only -- proficiency has no
 * ceiling in the contract, and a bar is a bar.
 */
export function SkillNode({ data }: { data: SkillNodeData }): React.ReactElement {
  const { skill, dormant, selected } = data
  const filled = Math.min(skill.proficiency, 100)

  return (
    <div
      data-testid={`skill-node-${skill.id}`}
      data-dormant={dormant}
      className={[
        'w-[200px] rounded-lg border-2 bg-card p-3 text-left shadow-sm transition-opacity',
        dormant ? 'opacity-40' : 'opacity-100',
        selected ? 'border-primary' : 'border-border',
      ].join(' ')}
    >
      <Handle type="target" position={Position.Top} />
      <p className="truncate font-semibold text-sm">{skill.name}</p>
      <p className="mt-1 line-clamp-2 text-muted-foreground text-xs">{skill.flavor}</p>
      <div className="mt-2 h-1.5 w-full rounded-full bg-muted">
        <div
          data-testid={`proficiency-${skill.id}`}
          className="h-1.5 rounded-full bg-primary"
          style={{ width: `${filled}%` }}
        />
      </div>
      <p className="mt-1 text-[10px] text-muted-foreground">
        {dormant ? 'dormant · ' : ''}
        {skill.proficiency.toFixed(1)}
      </p>
      <Handle type="source" position={Position.Bottom} />
    </div>
  )
}
