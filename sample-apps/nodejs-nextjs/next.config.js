/** @type {import('next').NextConfig} */
const nextConfig = {
  // Optimize for Cloud Run
  compress: true,
  poweredByHeader: false,
}

module.exports = nextConfig
