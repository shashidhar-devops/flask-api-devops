resource "aws_db_subnet_group" "main" {
  name       = "flask-api-db-subnet-group"
  subnet_ids = [aws_subnet.private_a.id, aws_subnet.private_b.id, aws_subnet.private_c.id]

  tags = {
    Name = "flask-api-db-subnet-group"
  }
}

resource "aws_security_group" "rds" {
  name        = "flask-api-rds-sg"
  description = "PostgreSQL access to RDS from EKS nodes only"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "flask-api-rds-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_nodes" {
  security_group_id            = aws_security_group.rds.id
  description                  = "PostgreSQL from EKS cluster security group"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
}

resource "aws_db_instance" "main" {
  identifier = "flask-api-db"

  engine                     = "postgres"
  engine_version             = "15"
  auto_minor_version_upgrade = true

  instance_class = "db.t4g.micro"

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  multi_az = true

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false

  username                    = "dbadmin"
  manage_master_user_password = true
  db_name                     = "flaskapi"

  backup_retention_period = 7
  backup_window           = "20:00-20:30"
  maintenance_window      = "sun:21:00-sun:21:30"
  apply_immediately       = true

  skip_final_snapshot = true
  deletion_protection = false

  tags = {
    Name = "flask-api-db"
  }
}
