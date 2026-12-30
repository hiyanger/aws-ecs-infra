variable "region" {
  description = "リソースを作るリージョン"
  type        = string
  default     = "ap-northeast-1"
}

variable "name_prefix" {
  description = "全リソース名の先頭に付ける名前。persistent側と同じ値にする"
  type        = string
  default     = "ecs-demo"
}
