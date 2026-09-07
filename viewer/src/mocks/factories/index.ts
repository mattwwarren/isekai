import { faker } from '@faker-js/faker'

// Seed for reproducible data across test runs
faker.seed(12345)

export * from './actor'
export { faker }
