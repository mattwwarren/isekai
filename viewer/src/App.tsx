import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { lazy, Suspense, useMemo } from 'react'
import { BrowserRouter, Route, Routes } from 'react-router-dom'
import { ErrorBoundary, LoadingSpinner, RouteErrorBoundary } from '@/components/shared'
import { Toaster } from '@/components/ui/sonner'

const TreeViewerPage = lazy(() => import('@/features/tree/TreeViewerPage'))
const NotFoundPage = lazy(() => import('@/features/not-found/NotFoundPage'))

/**
 * One route and no auth.
 *
 * The viewer reads world-scoped oracle routes that carry no user or tenant
 * identity at all -- they stand behind the shared X-Isekai-Token secret
 * instead -- so the template's AuthProvider, ProtectedRoute and login routes
 * have nothing to protect here and are gone rather than left wired to a
 * provider that would never be configured.
 */
function App(): React.ReactElement {
  // Created with useMemo for React StrictMode safety: StrictMode double-invokes
  // component functions, and a bare `new QueryClient()` would make two.
  const queryClient = useMemo(
    () =>
      new QueryClient({
        defaultOptions: {
          queries: {
            staleTime: 1000 * 60 * 5,
            gcTime: 1000 * 60 * 10,
            refetchOnWindowFocus: false,
            retry: 3,
            retryDelay: (attemptIndex) => Math.min(1000 * 2 ** attemptIndex, 30000),
          },
        },
      }),
    []
  )

  return (
    <ErrorBoundary>
      <QueryClientProvider client={queryClient}>
        <BrowserRouter>
          <Suspense
            fallback={
              <div className="flex h-screen items-center justify-center">
                <LoadingSpinner />
              </div>
            }
          >
            <Routes>
              <Route errorElement={<RouteErrorBoundary />}>
                <Route path="/worlds/:world/actors/:actor" element={<TreeViewerPage />} />
                <Route path="*" element={<NotFoundPage />} />
              </Route>
            </Routes>
          </Suspense>
        </BrowserRouter>
        <Toaster />
      </QueryClientProvider>
    </ErrorBoundary>
  )
}

export default App
