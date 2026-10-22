# AL2023 EKS-optimized AMIs use nodeadm for bootstrapping instead of bootstrap.sh.
# The userdata must be in MIME multipart format with application/node.eks.aws content type.
locals {
  node-userdata = <<-USERDATA
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="BOUNDARY"

--BOUNDARY
Content-Type: application/node.eks.aws

---
apiVersion: node.eks.aws/v1alpha1
kind: NodeConfig
spec:
  cluster:
    name: ${var.environment_name}
    apiServerEndpoint: ${aws_eks_cluster.cluster.endpoint}
    certificateAuthority: ${aws_eks_cluster.cluster.certificate_authority[0].data}
    cidr: ${aws_eks_cluster.cluster.kubernetes_network_config[0].service_ipv4_cidr}

--BOUNDARY--
USERDATA
}

resource "aws_launch_configuration" "asg_nodes" {
  for_each = var.asg_nodes

  iam_instance_profile = aws_iam_instance_profile.node.name
  image_id             = data.aws_ssm_parameter.amis["AL2023_x86_64_STANDARD"].value
  instance_type        = each.value.instance_type
  name_prefix          = "${var.environment_name}-nodes-${each.key}"
  spot_price           = each.value.spot_price
  security_groups = [
    aws_eks_cluster.cluster.vpc_config[0].cluster_security_group_id,
    aws_security_group.node.id
  ]
  user_data_base64            = base64encode(local.node-userdata)
  associate_public_ip_address = each.value.nodes_in_public_subnet

  root_block_device {
    volume_size = each.value.node_disk_size
    encrypted   = true
  }

  lifecycle {
    create_before_destroy = true
    # The AMI is read from SSM's "latest recommended" parameter, so without this every new
    # AMI AWS publishes shows up as a replacement. A move to a newer image is a deliberate
    # step: terraform apply -replace='module.<eks>.aws_launch_configuration.asg_nodes["<pool>"]'.
    ignore_changes = [image_id]
  }
}

resource "aws_autoscaling_group" "asg_nodes" {
  for_each = var.asg_nodes

  desired_capacity      = each.value.nodes_desired_capacity
  launch_configuration  = aws_launch_configuration.asg_nodes[each.key].id
  max_size              = each.value.nodes_max_size
  min_size              = each.value.nodes_min_size
  name                  = "${var.environment_name}-nodes-${each.key}"
  max_instance_lifetime = each.value.max_instance_lifetime

  vpc_zone_identifier = length(each.value.subnet_ids) == 0 ? (each.value.nodes_in_public_subnet ? aws_subnet.public.*.id : aws_subnet.private.*.id) : each.value.subnet_ids

  enabled_metrics = lookup(each.value, "node_enabled_metrics", [
    "GroupDesiredCapacity",
    "GroupInServiceCapacity",
    "GroupInServiceInstances",
    "GroupMaxSize",
    "GroupMinSize",
    "GroupPendingCapacity",
    "GroupPendingInstances",
    "GroupStandbyCapacity",
    "GroupStandbyInstances",
    "GroupTerminatingCapacity",
    "GroupTerminatingInstances",
    "GroupTotalCapacity",
    "GroupTotalInstances"
  ])

  tag {
    key                 = "Name"
    value               = "${var.environment_name}-nodes-${each.key}"
    propagate_at_launch = true
  }
  tag {
    key                 = "kubernetes.io/cluster/${var.environment_name}"
    value               = "owned"
    propagate_at_launch = true
  }
  tag {
    key                 = "k8s.io/cluster-autoscaler/${var.environment_name}"
    value               = "owned"
    propagate_at_launch = true
  }
  tag {
    key                 = "k8s.io/cluster-autoscaler/enabled"
    value               = "TRUE"
    propagate_at_launch = true
  }
  tag {
    key                 = "KubespotEnvironment"
    value               = var.environment_name
    propagate_at_launch = true
  }
  tag {
    key                 = "karpenter.sh/discovery"
    value               = var.environment_name
    propagate_at_launch = true
  }
}
