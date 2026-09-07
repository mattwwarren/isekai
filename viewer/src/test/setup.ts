import '@testing-library/jest-dom'
import { setupServer } from 'msw/node'
import { handlers, resetAllHandlers } from '@/mocks/handlers'

// Create MSW server for test environment
export const server = setupServer(...handlers)

// React Flow measures its container before it renders nodes, and jsdom
// implements none of the three APIs it uses to do that. Stubbed rather than
// mocked away, so the canvas still mounts and its nodes are really in the DOM.
class ResizeObserverStub {
  observe(): void {}
  unobserve(): void {}
  disconnect(): void {}
}

class DOMMatrixStub {
  m22 = 1
}

Object.defineProperty(globalThis, 'ResizeObserver', { writable: true, value: ResizeObserverStub })
Object.defineProperty(globalThis, 'DOMMatrixReadOnly', { writable: true, value: DOMMatrixStub })
Object.defineProperty(globalThis, 'DOMMatrix', { writable: true, value: DOMMatrixStub })

if (!Element.prototype.getBoundingClientRect.toString().includes('stub')) {
  Element.prototype.getBoundingClientRect = function stub(): DOMRect {
    return {
      x: 0,
      y: 0,
      width: 800,
      height: 600,
      top: 0,
      left: 0,
      right: 800,
      bottom: 600,
      toJSON: () => ({}),
    } as DOMRect
  }
}

// Establish API mocking before all tests
beforeAll(() => server.listen({ onUnhandledRequest: 'error' }))

// Reset handlers and mock data after each test for isolation
afterEach(() => {
  server.resetHandlers()
  resetAllHandlers()
})

// Clean up after all tests are done
afterAll(() => server.close())
