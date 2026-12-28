resource "aws_vpc" "hermes" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true

  tags = { Name = "${var.project}-vpc" }
}

resource "aws_internet_gateway" "hermes" {
  vpc_id = aws_vpc.hermes.id

  tags = { Name = "${var.project}-igw" }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.hermes.id
  cidr_block              = var.subnet_cidr
  availability_zone       = var.availability_zone
  map_public_ip_on_launch = true

  tags = { Name = "${var.project}-public-subnet" }
}

# One more public subnet per extra AZ, so the ASG can spread across AZs (more
# spot capacity pools, and an AZ event no longer takes the single pool down).
# /data follows the instance because it is restored from a regional snapshot
# into a volume created in the launch AZ — see templates/user_data_body.sh.
resource "aws_subnet" "extra" {
  for_each = toset(var.extra_availability_zones)

  vpc_id                  = aws_vpc.hermes.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, index(var.extra_availability_zones, each.key) + 2)
  availability_zone       = each.key
  map_public_ip_on_launch = true

  tags = { Name = "${var.project}-public-subnet-${each.key}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.hermes.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.hermes.id
  }

  tags = { Name = "${var.project}-public-rt" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "extra" {
  for_each = aws_subnet.extra

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}
