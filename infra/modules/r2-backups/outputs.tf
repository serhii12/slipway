output "bucket_name" {
  description = "Name of the R2 bucket, the R2_BUCKET of the app's backup accessory."
  value       = cloudflare_r2_bucket.this.name
}
